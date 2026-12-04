-- ================================================================================================
-- Synchronize.dbo.pr_synchronizeCommands
--
-- The core of SQLFed, run continuously by the Synchronize job. Each loop uploads this node's new
-- COMMANDS to FedMaster and downloads new commands from FedMaster, applying them locally with
-- dynamic SQL in order, skipping any already applied, and updating commandSynch. It handles faults
-- with alerting and retry: FedMaster linked server or its alternate missing, the FedMaster role
-- unexpectedly assigned to or removed from this node, the FedMaster server changing, a
-- SynchronizeStop request, a FedMaster loop, connection faults, gaps in COMMANDS or REMOTECOMMANDS
-- keys, and more than 30 minutes of either waiting. It also carries out a graceful FedMaster
-- failover when FedMaster signals one.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_synchronizeCommands]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE procedure [dbo].[pr_synchronizeCommands]
as
begin
    -- this is designed to run continuously
    declare @bReadOnly bit
	declare @cAlertFrom varchar(500)
	set @cAlertFrom = (select top 1 settingValue from dm_settings where settingName = 'AlertFrom')
	declare @cAlertTo varchar(500)
	set @cAlertTo = (select top 1 settingValue from dm_settings where settingName = 'AlertTo')
    set @bReadOnly = 0

    set nocount on

	if not exists (select top 1 name from sysobjects where name = 'synchronizerLog')
		create table synchronizerLog (ukey int identity, ymd dateTime default getDate(), logMessage varchar(1000))

	insert into synchronizerLog (logMessage) values ('Synchronizer starting')

	delete from synchronizerLog where ymd < dateadd(hour, -24, getDate())

    declare @databaseDates table (databaseName varchar(100), lastBackupDate dateTime)

    insert into @databaseDates
    select
        isnull(b.database_name, '') as dbName ,
        max(backup_finish_date) as backupDate

        from msdb.dbo.backupset b
        join msdb.dbo.backupmediafamily d on b.media_set_id = d.media_set_id
        where b.database_name not in ('master', 'model', 'msdb', 'tempdb', 'distribution', 'aspstate', 'reportServerTempDB')
            and b.type in ('D', 'L')
        group by isnull(b.database_name, '')

    if not exists (select top 1 ukey from commandSynch (nolock))
        insert into commandSynch (lastDownloadedCommand, lastUploadedCommand) values (0,0)

    set @bReadOnly = (select top 1 isnull(isReadOnly, 0) from commandSynch (nolock))

    declare @cSubject varchar(500)
    declare @dLastUpload dateTime
    declare @dLastDownload dateTime
    declare @dLastMasterDownload dateTime
    declare @nLastUploadedCommand bigint
    declare @nLastCommandToUpload bigint
    declare @nLastDownloadedCommand bigint
    declare @nLastCommandToDownload bigint
    declare @nLastMasterDownloadedCommand bigint
    declare @nLastMasterCommandToDownload bigint
    declare @nUkeyCommand int
    declare @nUkeyOriginal bigint
    declare @cSQLString nvarchar(4000)
    declare @cCommandString nvarchar(max)
    declare @cDatabaseName varchar(100)
    declare @cTableName varchar(100)
    declare @dTransactionStartDate dateTime
    declare @nRowCount int
    declare @nCounter int
    declare @nRowCountExpected int
    declare @nTimeOffsetMS int
    declare @dLastTimeCheck dateTime
    declare @cErrorMessage varchar(8000)
    declare @cMasterServerName varchar(100)
    declare @bIsSlave bit
    declare @dLastError dateTime
	declare @nNumApplyErrors int
	declare @cUse varchar(100)
	declare @cFedMasterUse varchar(100)
	declare @nTimeRange int
	declare @nNumCommands int
	declare @nCommandThreshold int
	declare @nMaxUploadMinutes int
	declare @nLoopCounter bigint
	declare @bVerboseLogging bit
	declare @dRightNow dateTime
	declare @bIsSlowPipe bit
	declare @nRowCountAtMaster int
	declare @dLastMasterSwitchCheck dateTime
	declare @dLastSelfMasterCheck dateTime
	declare @bFirstLoop bit

    set @nTimeOffsetMS = 0
	set @nNumApplyErrors = 0
	set @nLoopCounter = 0
	set @bFirstLoop = 1

	--*****************************************************************************************************************
	--*****************************************************************************************************************
	-- this is necessary for the bulk transfer model

	declare @cTargetFileServer varchar(500)
	declare @cTargetFileServerPath varchar(500)

	--if [SERVER IS IN DESIGNATED ENVIRONMENT]@@SERVERNAME like 'AMS%'
	--begin
	--	set @cTargetFileServer = [NAME OF SERVER]
	--	set @cTargetFileServerPath = '\\[NAME OF SERVER]\[SHARE NAME]'
	--end


	--*****************************************************************************************************************
	--*****************************************************************************************************************

	if not exists (select top 1 settingValue from dm_settings where settingName = 'Command Threshold')
		insert into dm_settings (settingName, settingValue) values ('Command Threshold', '10000')

	set @nCommandThreshold = (select top 1 settingValue from dm_settings where settingName = 'Command Threshold')
	if isnull(@nCommandThreshold, 0) = 0
		set @nCommandThreshold = 10000

	--*****************************************************************************************************************
	--*****************************************************************************************************************

	if not exists (select top 1 settingValue from dm_settings where settingName = 'Is Slow Pipe')
	begin
		-- Set 'Is Slow Pipe' to 1 on nodes that are far from FedMaster (the installer's -SlowPipe switch)
		insert into dm_settings (settingName, settingValue) values ('Is Slow Pipe', '0')
	end

	set @bIsSlowPipe = (select top 1 settingValue from dm_settings where settingName = 'Is Slow Pipe')
	if @bIsSlowPipe is null
		set @bIsSlowPipe = 0

	--*****************************************************************************************************************
	--*****************************************************************************************************************

	if not exists (select top 1 settingValue from dm_settings where settingName = 'Verbose Logging')
		insert into dm_settings (settingName, settingValue) values ('Verbose Logging', '0')

	set @bVerboseLogging = (select top 1 settingValue from dm_settings where settingName = 'Verbose Logging')
	if @bVerboseLogging is null
		set @bVerboseLogging = 0

	--*****************************************************************************************************************
	--*****************************************************************************************************************

	if not exists (select top 1 settingValue from dm_settings where settingName = 'Max Upload Minutes')
		insert into dm_settings (settingName, settingValue) values ('Max Upload Minutes', '10000')

	set @nMaxUploadMinutes = (select top 1 settingValue from dm_settings where settingName = 'Max Upload Minutes')
	if isnull(@nMaxUploadMinutes, 0) = 0
		set @nMaxUploadMinutes = 60*12

	--*****************************************************************************************************************
	--*****************************************************************************************************************
	-- decide if we are using PRIMARY or SECONDARY FedMaster

	if not exists (select top 1 settingValue from dm_settings where settingName = 'FederationUse')
		insert into dm_settings (settingName, settingValue) values ('FederationUse', 'Primary')

	set @cUse = (select top 1 settingValue from dm_settings where settingName = 'FederationUse')
	if isnull(@cUse, '') = ''
		set @cUse = 'Primary'

	insert into synchronizerLog (logMessage) values ('Using ' + @cUse)

	--*****************************************************************************************************************
	--*****************************************************************************************************************
    -- this code will handle changing the MASTER
    if (select top 1 settingValue from dm_settings where settingName = 'Federation') <> 'Master'
	begin
        -- this will run if this node is a SLAVE

		insert into synchronizerLog (logMessage) values ('I am slave')

		-- if FedMaster linked server is missing
		if not exists (select top 1 srvid from master.dbo.sysservers where srvname = 'FEDERATIONMASTER.PRO')
			and @cUse = 'Primary'
		begin
            set @cErrorMessage = 'FederationMaster Linked Server is missing from ' + @@SERVERNAME
            insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

			-- disable myself
            exec msdb.dbo.sp_update_job @job_name = N'SQLFed - Synchronize', @enabled = 0

			-- kick out
			return
		end

		-- if FedMaster2 linked server is missing
		if not exists (select top 1 srvid from master.dbo.sysservers where srvname = 'FEDERATIONMASTER2.PRO')
			and @cUse = 'Secondary'
		begin
            set @cErrorMessage = 'FederationMaster Linked Server is missing from ' + @@SERVERNAME
            insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

			-- disable myself
            exec msdb.dbo.sp_update_job @job_name = N'SQLFed - Synchronize', @enabled = 0

			-- kick out
			return
		end

        if @cUse = 'Primary'
			set @cMasterServerName = (select top 1 serverName from openquery([FEDERATIONMASTER.PRO], 'select @@servername as serverName'))
		else
			set @cMasterServerName = (select top 1 serverName from openquery([FEDERATIONMASTER2.PRO], 'select @@servername as serverName'))

		insert into synchronizerLog (logMessage) values ('Master is ' + @cMasterServerName)

		-- if I am now the master, deal with it and restart the job
		-- select @@servername
        if @cMasterServerName = @@servername
		begin
			insert into synchronizerLog (logMessage) values ('Restarting to assume master role')

			insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', 'I (' + @@servername + ') have become MASTER. Restarting Synchronizer to assume the new role.')

			-- because I know I'm slave, I need to explicitly update this line now
			update dm_settings set settingValue = 'Master' where settingName = 'Federation'

			-- now, kick out and let the job restart and try again, knowing from the start that I am MASTER now
			return
		end
		else
			set @bIsSlave = 1

        if exists (select top 1 settingValue from dm_settings where settingName = 'FederationMasterServerName')
        begin
            if (select settingValue from dm_settings where settingName = 'FederationMasterServerName') <> @cMasterServerName
            begin
				insert into synchronizerLog (logMessage) values ('Master has switched to ' + @cMasterServerName)

                -- here, the master has changed and we need to deal with it gracefully so we don't download duplicate commands
                set @cErrorMessage = 'Master has switched to ' + @cMasterServerName
                insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

                -- the UKEY value in commandSynch.lastDownloadedCommand will be specific to UKEY in synchronize.dbo.remoteCommands on the old MASTER
                -- the code knows to de-dup, so it'll take a little longer on the first pass, but should self correct
                update commandSynch set lastDownloadedCommand = 0

                -- the UKEY value in commandSynch.lastMasterDownloadedCommand will be specific to UKEY in synchronize.dbo.commands on the old MASTER
                -- the code knows to de-dup, so it'll take a little longer on the first pass, but should self correct
                update commandSynch set lastMasterDownloadedCommand = 0

                update dm_settings set settingValue = @cMasterServerName where settingName = 'FederationMasterServerName'
            end
        end
        else
        begin
			insert into synchronizerLog (logMessage) values ('Creating FederationMasterServerName record in dm_settings')

            -- here, we're hitting this code for the first time and no action is needed other than logging the current name
            -- we don't know whether master has changed or not, since there's no record
            insert into dm_settings (settingName, settingValue) values ('FederationMasterServerName', @cMasterServerName)

            -- this one time update will clean up any remoteCommands tagged only with MASTER .. we need to know who the MASTER is
            update remoteCommands set serverName = @cMasterServerName where serverName = 'master'
        end

        -- every time a SLAVE starts up, check with MASTER for the last successfully uploaded command
		-- we do this so that under NO circumstances will I upload duplicates, or commands due to mismatched retention windows
        -- select * from openquery([FEDERATIONMASTER.PRO], 'select servername, max(ukey_local) as ukey_local from synchronize.dbo.remoteCommands group by serverName') where serverName = @@servername
        if @cUse = 'Primary'
			set @nLastUploadedCommand = (select top 1 ukey_local from openquery([FEDERATIONMASTER.PRO], 'select servername, max(ukey_local) as ukey_local from synchronize.dbo.remoteCommands (nolock) group by serverName ') where serverName = @@servername)
		else
			set @nLastUploadedCommand = (select top 1 ukey_local from openquery([FEDERATIONMASTER2.PRO], 'select servername, max(ukey_local) as ukey_local from synchronize.dbo.remoteCommands (nolock) group by serverName ') where serverName = @@servername)

        set @nLastUploadedCommand = isnull(@nLastUploadedCommand, 0)

		insert into synchronizerLog (logMessage) values ('My last command at MASTER is ' + convert(varchar(20), isnull(@nLastUploadedCommand, 0)))

		if (select count(*) from commands) = 0
		begin
			set @nLastUploadedCommand = 0
			update commandSynch set lastUploadedCommand = 0

			insert into synchronizerLog (logMessage) values ('My COMMANDs are empty; resetting lastUploadedCommand')
		end
		else
			update commandSynch set lastUploadedCommand = @nLastUploadedCommand

        set @nLastUploadedCommand = 0
    end
    else
    begin
		insert into synchronizerLog (logMessage) values ('I am master')

        -- this will run if this node is the MASTER
        set @bIsSlave = 0
        set @cMasterServerName = @@servername

        update dm_settings set settingValue = @cMasterServerName where settingName = 'FederationMasterServerName'
    end

    -- send a message indicating START and who is master/slave
    set @cErrorMessage = 'Synchronizer starting on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. Master: ' + isnull(@cMasterServerName, 'N/A') + '. '
    insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)
	insert into synchronizerLog (logMessage) values (@cErrorMessage)

    create table #commands (ukey bigint identity, databaseName varchar(100), tableName varchar(100), commandString varchar(max), ukey_original bigint)
    create clustered index ix_tmp_commands on #commands (ukey) with fillfactor = 80

	create table #output (widestring varchar(max))
    create table #remoteCommands (ymd dateTime, servername varchar(100), ukey_local bigint, databasename varchar(100), tablename varchar(100), commandString varchar(max))

    while 3=3
    begin

		-- every thousand loops, check for new parameters which are SOFT
		if @nLoopCounter % 1000 = 0
		begin
			set @bVerboseLogging = (select top 1 settingValue from dm_settings where settingName = 'Verbose Logging')
			if @bVerboseLogging is null
				set @bVerboseLogging = 0

			set @nLoopCounter = 0
		end

		if @bVerboseLogging = 1
			insert into synchronizerLog (logMessage) values ('Loop ' + convert(varchar(20), @nLoopCounter))

		set @dRightNow = getDate()

        --**************************************************************************************************************************************
        --**************************************************************************************************************************************
        -- check for stop flag
        if exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
        begin
            --set @cErrorMessage = 'Synchronizer stopping and disabling job on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + ' in response to SynchronizeStop semaphore.'
            --insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

            set @cSubject = 'Synchronizer stopping and disabling job on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + ' in response to SynchronizeStop semaphore. Initiate incident response.'
            set @cErrorMessage = 'Synchronizer stopping and disabling job on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + ' in response to SynchronizeStop semaphore.'

            exec pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cErrorMessage

			insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - stop and disable', @cErrorMessage)

            begin try
                -- disable myself
                exec msdb.dbo.sp_update_job @job_name = N'SQLFed - Synchronize', @enabled = 0
            end try
            begin catch
                insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - stop and disable', ERROR_MESSAGE())

                print 'something bad happened here'
                print error_message()
            end catch

            delete from dm_settings where settingName = 'SynchronizeStop'
            return
        end

        --**************************************************************************************************************************************
        --**************************************************************************************************************************************

        truncate table #remoteCommands

        select top 1
            @dLastDownload = lastDownload,
            @dLastMasterDownload = lastMasterDownload,
            @dLastUpload = lastUpload,
            @nLastMasterDownloadedCommand = lastMasterDownloadedCommand,
            @nLastDownloadedCommand = lastDownloadedCommand,
            @nLastUploadedCommand = lastUploadedCommand
            from commandSynch

        set @nLastUploadedCommand = ISNULL(@nLastUploadedCommand, 0)

        set @nLastCommandToUpload = (select MAX(ukey) from commands (nolock))
        set @nLastCommandToUpload = ISNULL(@nLastCommandToUpload, 0)

        --**************************************************************************************************************************************
        --**************************************************************************************************************************************
        -- error checking before normal processing

        -- check to see if someone has switched me from slave to master.
        if (select settingValue from dm_settings where settingName = 'Federation') = 'Master'
            and @bIsSlave = 1
        begin
            set @cErrorMessage = 'Synchronizer on ' + @@servername + ' has been switched from slave to master without shutting down cleanly at ' + convert(varchar(20), getDate(), 120) + '. '
            insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

            -- abort. this is bad.
            return
        end

        -- check to see if someone has switched me from master to slave.
        if (select settingValue from dm_settings where settingName = 'Federation') = 'Slave'
            and @bIsSlave = 0
        begin
            set @cErrorMessage = 'Synchronizer on ' + @@servername + ' has been switched from master to slave without shutting down cleanly at ' + convert(varchar(20), getDate(), 120) + '. '
            insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

            -- abort. this is bad.
            return
        end

        -- check to see if someone has switched my master out from under me
        if @bIsSlave = 1
        begin
			-- this is super unlikely, so only check this once per minute
			if datediff(second, @dLastMasterSwitchCheck, getDate()) > 60 or @dLastMasterSwitchCheck is null
			begin
				if @cUse = 'Primary'
				begin
					if (select top 1 serverName from openquery([FEDERATIONMASTER.PRO], 'select @@servername as serverName')) <> @cMasterServerName
					begin
						set @cErrorMessage = 'Synchronize master for ' + @@servername + ' was switched from ' + isnull(@cMasterServerName, 'N/A') + ' without shutting down cleanly at ' + convert(varchar(20), getDate(), 120) + '. '
						insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

						-- abort. this is bad.
						return
					end
				end
				else
				begin
					if (select top 1 serverName from openquery([FEDERATIONMASTER2.PRO], 'select @@servername as serverName')) <> @cMasterServerName
					begin
						set @cErrorMessage = 'Synchronize master for ' + @@servername + ' was switched from ' + isnull(@cMasterServerName, 'N/A') + ' without shutting down cleanly at ' + convert(varchar(20), getDate(), 120) + '. '
						insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

						-- abort. this is bad.
						return
					end
				end

				set @dLastMasterSwitchCheck = getDate()
			end
        end

        -- check to see if someone has switched the master record in dm_settings
        if @bIsSlave = 1
            and (select top 1 settingValue from dm_settings where settingName = 'FederationMasterServerName') <> @cMasterServerName
        begin
            set @cErrorMessage = 'Synchronize master for ' + @@servername + ' was switched in dm_settings from ' + isnull(@cMasterServerName, 'N/A') + ' without shutting down cleanly at ' + convert(varchar(20), getDate(), 120) + '. '
            insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

            -- don't do this, otherwise the master-switch logic at the top of this code won't know to reset the loadUploaded/lastDownloaded values
			---- put it back
            --update dm_settings set settingValue = @cMasterServerName where settingName = 'FederationMasterServerName'

            -- abort. this is bad.
            return
        end

		-- if I am Master and FederationUse says to use Secondary and I'm Primary, then switch my role to SLAVE
		if @bIsSlave = 0
		begin
			set @cUse = (select top 1 settingValue from dm_settings where settingName = 'FederationUse')
			if isnull(@cUse, '') = ''
				set @cUse = 'Primary'

			-- set @cFederationMasterServerName to the current FedMaster's name
			if @cUse = 'Primary'
				set @cMasterServerName = (select top 1 serverName from openquery([FEDERATIONMASTER.PRO], 'select @@servername as serverName'))
			else
				set @cMasterServerName = (select top 1 serverName from openquery([FEDERATIONMASTER2.PRO], 'select @@servername as serverName'))

			-- if @cFederationMasterServerName is NOT me, then exit
            if @cMasterServerName <> @@servername
			begin
				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', 'My role has changed. I am no longer FedMaster.')

				-- make sure I know that I'm not in charge any more
				update dm_settings set settingValue = 'Slave' where settingName = 'Federation'

				return
			end
		end

        -- trigger a switch to secondary, by checking primary (and vice versa)
        if @bIsSlave = 1
        begin
			if @cUse = 'Primary'
			begin
				set @cFedMasterUse = (select top 1 settingValue from openquery([FEDERATIONMASTER.PRO], 'select settingValue from synchronize.dbo.dm_settings where settingName = ''FederationUse'''))
				if isnull(@cFedMasterUse, '') = ''
					set @cFedMasterUse = 'Primary'
			end
			else
			begin
				set @cFedMasterUse = (select top 1 settingValue from openquery([FEDERATIONMASTER2.PRO], 'select settingValue from synchronize.dbo.dm_settings where settingName = ''FederationUse'''))
				if isnull(@cFedMasterUse, '') = ''
					set @cFedMasterUse = 'Secondary'
			end

			if isnull(@cUse, 'Primary') <> isnull(@cFedMasterUse, 'Primary')
			begin
				-- here we switch from Primary to Secondary FedMaster

				set @cErrorMessage = 'Synchronizer switching from ' + isnull(@cUse, 'Primary') + ' to ' + isnull(@cFedMasterUse, 'Primary') + ' at ' + convert(varchar(20), getDate(), 120) + '. '
				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

				-- carry the new setting forward to this node
				update dm_settings set settingValue = isnull(@cFedMasterUse, 'Primary') where settingName = 'FederationUse'

				-- exit this run and allow the job to restart and do its thing
				return
			end
        end

		-- check to see if someone has pointed my master back on me
        if @bIsSlave = 1
		begin
			-- this is super unlikely. only check once per minute.

			if datediff(second, @dLastSelfMasterCheck, getDate()) > 60 or @dLastSelfMasterCheck is null
			begin
				if @cUse = 'Primary'
				begin
					if (select top 1 serverName from openquery([FEDERATIONMASTER.PRO], 'select @@servername as serverName')) = @@servername
					begin
						set @cErrorMessage = 'Synchronize master (primary) for ' + @@servername + ' is set to ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. I will restart myself and act as master. '
						insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

						-- make sure I know that I'm the master
						update dm_settings set settingValue = 'Master' where settingName = 'Federation'

						-- abort. this is bad.
						return
					end
				end

				if @cUse = 'Secondary'
				begin
					if (select top 1 serverName from openquery([FEDERATIONMASTER2.PRO], 'select @@servername as serverName')) = @@servername
					begin
						set @cErrorMessage = 'Synchronize master (secondary) for ' + @@servername + ' is set to ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. I will restart myself and act as master. '
						insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

						-- make sure I know that I'm the master
						update dm_settings set settingValue = 'Master' where settingName = 'Federation'

						-- abort. this is bad.
						return
					end
				end

				set @dLastSelfMasterCheck = getDate()
			end

			if @cMasterServerName = @@servername
			begin
                set @cErrorMessage = 'Synchronize master (' + isnull(@cUse, 'N/A') + ') for ' + @@servername + ' is set to ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. I will restart myself and act as master. '
                insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

				-- make sure I know that I'm the master
				update dm_settings set settingValue = 'Master' where settingName = 'Federation'

                -- abort. this is bad.
                return
			end


    --        if @cMasterServerName = @@servername
    --            or ((select top 1 serverName from openquery([FEDERATIONMASTER.PRO], 'select @@servername as serverName')) = @@servername and @cUse = 'Primary')
				--or ((select top 1 serverName from openquery([FEDERATIONMASTER2.PRO], 'select @@servername as serverName')) = @@servername and @cUse = 'Secondary')
    --        begin
    --            set @cErrorMessage = 'Synchronize master for ' + @@servername + ' is set to ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. I will restart myself and act as master. '
    --            insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

				---- make sure I know that I'm the master
				--update dm_settings set settingValue = 'Master' where settingName = 'Federation'

    --            -- abort. this is bad.
    --            return
    --        end
        end

		-- check for exessive commands
		set @nRowCount = (select count(*) from commands (nolock) where ymd >= dateadd(minute, -5, getDate()))

		if @nRowCount > 50000
		begin
            set @cSubject = 'Synchronizer stopping on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. ' + convert(varchar(20), @nRowCount) + ' COMMANDS records are in my queue. Initiate incident response.'

            set @cErrorMessage = 'There was a severe error with the synchronizer. ' +
                convert(varchar(20), @nRowCount) + ' COMMANDS records are in my queue. Safety tripped. Stopping Synchronizer. Initiate incident response.'

            exec dbo.pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cErrorMessage

			if not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
				insert into dm_settings (settingName) values ('SynchronizeStop')

			continue -- restart the WHILE loop, which will pick up the SynchronizeStop semaphore
		end

        --**************************************************************************************************************************************
        --**************************************************************************************************************************************
        -- normal processing

        if @bIsSlave = 1
        begin
            -- we presume that when downloading commands and remote commands that de-duplication will happen automatically, given that the local
            -- commands and remotecommands all have the same data. however, if table maintenance is out of synch and one server trims more than
            -- another, and then we switch master, then old records could be re-run. this would also be true if a master became a slave, because
            -- we may be trimming commands and remotecommands back to different levels.

            --**************************************************************************************************************************************
            --**************************************************************************************************************************************
            -- download new remotecommands
            set @dLastDownload = GETDATE()

            begin try
                set @nLastDownloadedCommand = ISNULL(@nLastDownloadedCommand, 0)

				if @cUse = 'Primary'
					set @nLastCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER.PRO].synchronize.dbo.remoteCommands where ymd <= @dRightNow)
				else
					set @nLastCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER2.PRO].synchronize.dbo.remoteCommands where ymd <= @dRightNow)

                set @nLastCommandToDownload = ISNULL(@nLastCommandToDownload, 0)

                truncate table #remoteCommands

				if @bVerboseLogging = 1
					insert into synchronizerLog (logMessage) values (convert(varchar(20), @nLastCommandToDownload - @nLastDownloadedCommand) + ' REMOTECOMMANDS to download')

				-- check against the threshold
				if @nLastCommandToDownload - @nLastDownloadedCommand > @nCommandThreshold
					and @bIsSlowPipe = 1
				begin
					-- in this case we use BULK
					set @cErrorMessage = 'Initiating bulk transfer of ' + convert(varchar(20), @nLastCommandToDownload - @nLastDownloadedCommand) + ' REMOTECOMMANDS rows'
					insert into synchronizerLog (logMessage) values (@cErrorMessage)

					-- cause FEDMASTER to send via BCP/UFTP an export of REMOTECOMMANDS to my local fileserver
					if @cUse = 'Primary'
						begin
							set @cSQLString = 'del '+@cTargetFileServerPath+'\remoteCommands_'+@@servername+'.bcp'
							exec xp_cmdshell @cSQLString
							exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnRemoteCommands_bulk @nLastDownloadedCommand, @nLastCommandToDownload, @cTargetFileServer, @@servername
						end
					else
						begin
							set @cSQLString = 'del '+@cTargetFileServerPath+'\remoteCommands_'+@@servername+'.bcp'
							exec xp_cmdshell @cSQLString
							exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnRemoteCommands_bulk @nLastDownloadedCommand, @nLastCommandToDownload, @cTargetFileServer, @@servername
						end

					-- read the file in from my local fileserver
					if exists (select top 1 id from sysobjects where name = 'remotecommands_bulk')
						drop table remotecommands_bulk

					select top 0 ymd, servername, ukey_local, databaseName, tableName, commandString into remotecommands_bulk from remoteCommands

					truncate table #output

					set @cSQLString = 'bcp synchronize.dbo.remotecommands_bulk in ' + @cTargetFileServerPath + '\remoteCommands_' + @@servername + '.bcp -N -S -T'
					insert into #output (widestring)
					exec xp_cmdshell @cSQLString

					if @bVerboseLogging = 1
					begin
						insert into synchronizerLog (logMessage)
						select widestring from #output
					end


					insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
					select ymd, servername, ukey_local, databasename, tablename, commandString from synchronize.dbo.remotecommands_bulk

					set @nRowCount = @@rowcount
				end
				else
				begin
					if @cUse = 'Primary'
					begin
						insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
						exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnRemoteCommands @nLastDownloadedCommand, @nLastCommandToDownload
					end
					else
					begin
						insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
						exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnRemoteCommands @nLastDownloadedCommand, @nLastCommandToDownload
					end

					set @nRowCount = @@rowcount
				end

				if @bVerboseLogging = 1
					insert into synchronizerLog (logMessage) values (convert(varchar(20), @nRowCount) + ' REMOTECOMMANDS downloaded')

				set @nRowCountExpected = @nLastCommandToDownload - @nLastDownloadedCommand

                if @nRowCount <> @nRowCountExpected
                    and @nLastDownloadedCommand <> 0
                begin
					set @nRowCountAtMaster = 0

					if @cUse = 'Primary'
						set @nRowCountAtMaster = (select count(*) from [FEDERATIONMASTER.PRO].synchronize.dbo.remoteCommands where ukey > @nLastDownloadedCommand and ukey <= @nLastCommandToDownload)
					else
						set @nRowCountAtMaster = (select count(*) from [FEDERATIONMASTER2.PRO].synchronize.dbo.remoteCommands where ukey > @nLastDownloadedCommand and ukey <= @nLastCommandToDownload)
				end
				else
				begin
					set @nRowCountAtMaster = @nRowCount
				end


                -- the command IDs should be sequential, and none should be missed
                -- if I happen to grab remoteCommands in the middle of a big batch insert, and we have missing command IDs because of my NOLOCK,
                --      then wait a tick and try the download again?
                --      then retry a few times?
                --      then kick out and hope things are better in a minute when the job restarts?
                --      how to tell when we've intentionally skipped a few ukeys .. it isn't always bad
                if @nRowCount <> (@nLastCommandToDownload - @nLastDownloadedCommand)
                    and @nLastDownloadedCommand <> 0
					and @nRowCount <> @nRowCountAtMaster
--					and 3=4
                begin
                    set @nCounter = 0
                    set @nRowCountExpected = @nLastCommandToDownload - @nLastDownloadedCommand

					if @bVerboseLogging = 1
						insert into synchronizerLog (logMessage) values ('REMOTECOMMANDS download error, retry logic')

					-- retry up to 5 times
                    while @nCounter <= 5
                        and @nRowcount <> @nRowCountExpected
                        and not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
                    begin
                        -- wait 15 seconds, and retry
                        waitfor delay '00:00:15:000'
                        truncate table #remoteCommands

						if @nLastCommandToDownload - @nLastDownloadedCommand > @nCommandThreshold
							and @bIsSlowPipe = 1
						begin
							-- in this case we use BULK
							set @cErrorMessage = 'Initiating (retry #' + convert(varchar(20), @nCounter) + ') bulk transfer of ' + convert(varchar(20), @nLastCommandToDownload - @nLastDownloadedCommand) + ' REMOTECOMMANDS rows'
							insert into synchronizerLog (logMessage) values (@cErrorMessage)

							-- cause FEDMASTER to send via BCP/UFTP an export of REMOTECOMMANDS to my local fileserver
							if @cUse = 'Primary'
								begin
									set @cSQLString = 'del '+@cTargetFileServerPath+'\remoteCommands_'+@@servername+'.bcp'
									exec xp_cmdshell @cSQLString
									exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnRemoteCommands_bulk @nLastDownloadedCommand, @nLastCommandToDownload, @cTargetFileServer, @@servername
								end
							else
								begin
									set @cSQLString = 'del '+@cTargetFileServerPath+'\remoteCommands_'+@@servername+'.bcp'
									exec xp_cmdshell @cSQLString
									exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnRemoteCommands_bulk @nLastDownloadedCommand, @nLastCommandToDownload, @cTargetFileServer, @@servername
								end

							-- read the file in from my local fileserver
							if exists (select top 1 id from sysobjects where name = 'remotecommands_bulk')
								drop table remotecommands_bulk

							select top 0 ymd, servername, ukey_local, databaseName, tableName, commandString into remotecommands_bulk from remoteCommands

							truncate table #output

							set @cSQLString = 'bcp synchronize.dbo.remotecommands_bulk in ' + @cTargetFileServerPath + '\remoteCommands_' + @@servername + '.bcp -N -S -T'
							insert into #output (widestring)
							exec xp_cmdshell @cSQLString

							if @bVerboseLogging = 1
							begin
								insert into synchronizerLog (logMessage)
								select widestring from #output
							end

							insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
							select ymd, servername, ukey_local, databasename, tablename, commandString from synchronize.dbo.remotecommands_bulk

							set @nRowCount = @@rowcount
						end
						else
						begin
							if @cUse = 'Primary'
								set @nLastCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER.PRO].synchronize.dbo.remoteCommands)
							else
								set @nLastCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER2.PRO].synchronize.dbo.remoteCommands)

							set @nLastCommandToDownload = ISNULL(@nLastCommandToDownload, 0)
							set @nRowCountExpected = @nLastCommandToDownload - @nLastDownloadedCommand

							--set @cSQLString = 'select ymd, servername, ukey_local, databaseName, tableName, commandString from openquery([FEDERATIONMASTER.PRO], ''select * from synchronize.dbo.remoteCommands (nolock) where ukey > ' + convert(varchar(20), @nLastDownloadedCommand) + ' and ukey <= ' + convert(varchar(20), @nLastCommandToDownload) + ''')'

							--insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
							--exec(@cSQLString)

							if @cUse = 'Primary'
							begin
								insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
								exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnRemoteCommands @nLastDownloadedCommand, @nLastCommandToDownload
							end
							else
							begin
								insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
								exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnRemoteCommands @nLastDownloadedCommand, @nLastCommandToDownload
							end

							set @nRowCount = @@rowcount
						end

						if @bVerboseLogging = 1
							insert into synchronizerLog (logMessage) values (convert(varchar(20), @nRowCount) + ' REMOTECOMMANDS downloaded')


                        set @nCounter = @nCounter + 1
                    end

                    if @nRowCount = @nRowCountExpected
                    begin
                        -- I recovered from an error

                        set @cErrorMessage = 'Synchronizer on ' + @@servername + ' recovered from an error. ' +
                            'Expected to download ' + isnull(convert(varchar(20), @nRowCountExpected), 'N/A') + ' remoteCommands from master ' + isnull(@cMasterServerName, 'N/A') + ' ' +
                            'between ' + isnull(convert(varchar(20), @nLastDownloadedCommand), 'N/A') + ' and ' + isnull(convert(varchar(20), @nLastCommandToDownload), 'N/A') + '. ' +
                            'but took ' + convert(varchar(20), @nCounter) + ' extra tries at ' + convert(varchar(20), getDate(), 120) + ' to get them. '

                        insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - download remoteCommands', @cErrorMessage)
                    end
                    else
                    if @nRowCount <> @nRowCountExpected
                    begin
                        -- I was unable to recover from an error

						-- if we attempted a BULK transfer and it did not work
						-- then do not attempt to retry
						if @nLastCommandToDownload - @nLastDownloadedCommand > @nCommandThreshold
							and @bIsSlowPipe = 1
						begin
							-- in this case we lost a LOT of records, and it would not be prudent to continue looping and synchronizing .. we probably need to reseed

							set @cErrorMessage = 'There is a problem with BULK TRANSFER of REMOTECOMMANDS for the synchronizer on ' + @@servername + '. ' +
								'Expected to download ' + isnull(convert(varchar(20), @nRowCountExpected), 'N/A') + ' remoteCommands from master ' + isnull(@cMasterServerName, 'N/A') + ' ' +
								'between ' + isnull(convert(varchar(20), @nLastDownloadedCommand), 'N/A') + ' and ' + isnull(convert(varchar(20), @nLastCommandToDownload), 'N/A') + '. ' +
								'but got ' + convert(varchar(20), @nRowCount) + ' at ' + convert(varchar(20), getDate(), 120) + '. '

							insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - BULK download remoteCommands', @cErrorMessage)

							set @cSubject = 'Synchronizer stopping on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. There is a problem with BULK TRANSFER of REMOTECOMMANDS. Initiate incident response.'

							exec dbo.pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cErrorMessage

							if not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
								insert into dm_settings (settingName) values ('SynchronizeStop')

							continue -- restart the WHILE loop, which will pick up the SynchronizeStop semaphore

							return
						end

	                        set @cErrorMessage = 'There is a problem with the synchronizer on ' + @@servername + '. ' +
                            'Expected to download ' + isnull(convert(varchar(20), @nRowCountExpected), 'N/A') + ' remoteCommands from master ' + isnull(@cMasterServerName, 'N/A') + ' ' +
                            'between ' + isnull(convert(varchar(20), @nLastDownloadedCommand), 'N/A') + ' and ' + isnull(convert(varchar(20), @nLastCommandToDownload), 'N/A') + '. ' +
                            'but got ' + convert(varchar(20), @nRowCount) + ' at ' + convert(varchar(20), getDate(), 120) + '. ' +
                            'I tried 5 times to recover the missing records, but was unable to do so. Continuing without the missing rows.'

                        insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - download remoteCommands', @cErrorMessage)
                        set @dLastError = getDate()

                    end

                end

                delete from #remoteCommands where serverName = @@serverName

                update #remoteCommands set serverName = @cMasterServerName where serverName = 'master'

				set @nTimeRange = (select dateDiff(minute, min(ymd), max(ymd)) as numMinutes from #remoteCommands)
				set @nTimeRange = isnull(@nTimeRange, 0)

                -- if we are starting from scratch and have remoteCommands which say we've run before, then be very careful de-duplicating rows (or rows we have already applied and are so old they've been trimmed)
				-- or, if the incoming #remotecommands include more than 30 minutes worth of data, do this safety-check too
                if @nLastDownloadedCommand = 0
					or @nTimeRange > 30
                begin
					insert into synchronizerLog (logMessage) values ('Working with a new MASTER or found more than 30 minutes of REMOTECOMMANDS data')

                    if exists (select top 1 ukey from remoteCommands (nolock))
                    begin
                        -- remove any incoming remote commands which occur before commands from that same server we've already run
                        -- we do this because the incoming data may include rows we have trimmed
                        delete #remoteCommands
                            from #remoteCommands a
                            join (
                                select serverName, max(ymd) as ymd
                                    from remoteCommands (nolock)
                                    where isAppliedLocally = 1
                                    group by serverName
                                ) b on a.servername = b.servername
                                and a.ymd < b.ymd
                    end
                end

                -- remove any incoming remoteCommands rows which we already have locally
                delete #remoteCommands
                    from #remoteCommands a
                    join remoteCommands b on a.servername = b.serverName
                        and a.ukey_local = b.ukey_local

                insert into remoteCommands (ymd, servername, ukey_local, databaseName, tableName, commandString)
                select ymd, servername, ukey_local, databaseName, tableName, commandString
                    from #remoteCommands

                set @nLastDownloadedCommand = @nLastCommandToDownload
            end try
            begin catch
                insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - download remoteCommands', ERROR_MESSAGE())

                print 'something bad happened here'
                print error_message()
            end catch

            set @dLastMasterDownload = GETDATE()

            --**************************************************************************************************************************************
            --**************************************************************************************************************************************
            -- download new commands
            begin try

                set @nLastMasterDownloadedCommand = ISNULL(@nLastMasterDownloadedCommand, 0)

                if @cUse = 'Primary'
					set @nLastMasterCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER.PRO].synchronize.dbo.commands where ymd <= @dRightNow)
				else
					set @nLastMasterCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER2.PRO].synchronize.dbo.commands where ymd <= @dRightNow)

                set @nLastMasterCommandToDownload = ISNULL(@nLastMasterCommandToDownload, 0)

                truncate table #remoteCommands

				if @bVerboseLogging = 1
					insert into synchronizerLog (logMessage) values (convert(varchar(20), @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand) + ' COMMANDS to download')


				-- check against the threshold
				if @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand > @nCommandThreshold
					and @bIsSlowPipe = 1
				begin
					-- in this case we use BULK
					set @cErrorMessage = 'Initiating bulk transfer of ' + convert(varchar(20), @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand) + ' COMMANDS rows'
					insert into synchronizerLog (logMessage) values (@cErrorMessage)

					-- cause FEDMASTER to send via BCP/UFTP an export of REMOTECOMMANDS to my local fileserver
					if @cUse = 'Primary'
						begin
							set @cSQLString = 'del '+@cTargetFileServerPath+'\Commands_'+@@servername+'.bcp'
							exec xp_cmdshell @cSQLString
							exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnCommands_bulk @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload, @cTargetFileServer, @@servername
						end
					else
						begin
							set @cSQLString = 'del '+@cTargetFileServerPath+'\Commands_'+@@servername+'.bcp'
							exec xp_cmdshell @cSQLString
							exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnCommands_bulk @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload, @cTargetFileServer, @@servername
						end

					-- read the file in from my local fileserver
					if exists (select top 1 id from sysobjects where name = 'commands_bulk')
						drop table commands_bulk

					select top 0 ukey, ymd, databaseName, tableName, commandString, convert(varchar(500), null) as servername into commands_bulk from commands

					truncate table #output

					set @cSQLString = 'bcp synchronize.dbo.commands_bulk in ' + @cTargetFileServerPath + '\commands_' + @@servername + '.bcp -N -S -T'
					insert into #output (widestring)
					exec xp_cmdshell @cSQLString

					if @bVerboseLogging = 1
					begin
						insert into synchronizerLog (logMessage)
						select widestring from #output
					end

					-- COMMANDS from FedMaster are considered REMOTECOMMANDS locally .. they're all remote, unless they come from this server
					insert into #remoteCommands (ukey_local, ymd, databasename, tablename, commandString, servername)
					select ukey, ymd, databasename, tablename, commandString, servername from synchronize.dbo.commands_bulk

					set @nRowCount = @@rowcount
				end
				else
				begin
					if @cUse = 'Primary'
					begin
						insert into #remoteCommands (ukey_local, ymd, databasename, tablename, commandString, servername)
						exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnCommands @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload
					end
					else
					begin
						insert into #remoteCommands (ukey_local, ymd, databasename, tablename, commandString, servername)
						exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnCommands @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload
					end

					set @nRowCount = @@rowcount
				end

				if @bVerboseLogging = 1
					insert into synchronizerLog (logMessage) values (convert(varchar(20), @nRowCount) + ' COMMANDS downloaded')


				set @nRowCountExpected = @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand

                if @nRowCount <> @nRowCountExpected
                    and @nLastDownloadedCommand <> 0
                begin
					set @nRowCountAtMaster = 0

					if @cUse = 'Primary'
						set @nRowCountAtMaster = (select count(*) from [FEDERATIONMASTER.PRO].synchronize.dbo.commands where ukey > @nLastMasterDownloadedCommand and ukey <= @nLastMasterCommandToDownload)
					else
						set @nRowCountAtMaster = (select count(*) from [FEDERATIONMASTER2.PRO].synchronize.dbo.commands where ukey > @nLastMasterDownloadedCommand and ukey <= @nLastMasterCommandToDownload)
				end
				else
				begin
					set @nRowCountAtMaster = @nRowCount
				end

                -- the command IDs should be sequential, and none should be missed
                -- if I happen to grab remoteCommands in the middle of a big batch insert, and we have missing command IDs because of my NOLOCK,
                --      then wait a tick and try the download again?
                --      then retry a few times?
                --      then kick out and hope things are better in a minute when the job restarts?
                --      how to tell when we've intentionally skipped a few ukeys .. it isn't always bad
                if @nRowCount <> (@nLastMasterCommandToDownload - @nLastMasterDownloadedCommand)
                    and @nLastMasterDownloadedCommand <> 0
					and @nRowCountAtMaster <> @nRowCount
--					and 3=4
                begin

					if @bVerboseLogging = 1
						insert into synchronizerLog (logMessage) values ('COMMANDS download failure. Retry logic.')

                    set @nCounter = 0

                    while @nCounter <= 5
                        and @nRowcount <> @nRowCountExpected
                        and not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
                    begin
                        -- wait 15 seconds, and retry
                        waitfor delay '00:00:15:000'
                        truncate table #remoteCommands

						-- check against the threshold
						if @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand > @nCommandThreshold
							and @bIsSlowPipe = 1
						begin
							-- in this case we use BULK
							set @cErrorMessage = 'Initiating bulk transfer (retry #' + convert(varchar(20), @nCounter) + ') of ' + convert(varchar(20), @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand) + ' COMMANDS rows'
							insert into synchronizerLog (logMessage) values (@cErrorMessage)

							-- cause FEDMASTER to send via BCP/UFTP an export of REMOTECOMMANDS to my local fileserver
							if @cUse = 'Primary'
								begin
									set @cSQLString = 'del '+@cTargetFileServerPath+'\Commands_'+@@servername+'.bcp'
									exec xp_cmdshell @cSQLString
									exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnCommands_bulk @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload, @cTargetFileServer, @@servername
								end
							else
								begin
									set @cSQLString = 'del '+@cTargetFileServerPath+'\Commands_'+@@servername+'.bcp'
									exec xp_cmdshell @cSQLString
									exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnCommands_bulk @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload, @cTargetFileServer, @@servername
								end

							-- read the file in from my local fileserver
							if exists (select top 1 id from sysobjects where name = 'commands_bulk')
								drop table commands_bulk

							select top 0 ukey, ymd, databaseName, tableName, commandString, convert(varchar(500), null) as servername into commands_bulk from commands

							truncate table #output

							set @cSQLString = 'bcp synchronize.dbo.commands_bulk in ' + @cTargetFileServerPath + '\commands_' + @@servername + '.bcp -N -S -T'
							insert into #output (widestring)
							exec xp_cmdshell @cSQLString

							if @bVerboseLogging = 1
							begin
								insert into synchronizerLog (logMessage)
								select widestring from #output
							end

							-- COMMANDS from FedMaster are considered REMOTECOMMANDS locally .. they're all remote, unless they come from this server
							insert into #remoteCommands (ukey_local, ymd, databasename, tablename, commandString, servername)
							select ukey, ymd, databasename, tablename, commandString, servername from synchronize.dbo.commands_bulk

							set @nRowCount = @@rowcount
						end
						else
						begin
							-- we need to re-get this in case the master has had some kind of rollback and we're out of synch
							if @cUse = 'Primary'
								set @nLastMasterCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER.PRO].synchronize.dbo.commands)
							else
								set @nLastMasterCommandToDownload = (select MAX(ukey) from [FEDERATIONMASTER2.PRO].synchronize.dbo.commands)

							set @nLastMasterCommandToDownload = ISNULL(@nLastMasterCommandToDownload, 0)
							set @nRowCountExpected = @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand

							--set @cSQLString = 'select ymd, servername, ukey, databaseName, tableName, commandString from openquery([FEDERATIONMASTER.PRO], ''select *, @@servername as servername from synchronize.dbo.commands (nolock) where ukey > ' + convert(varchar(20), @nLastMasterDownloadedCommand) + ' and ukey <= ' + convert(varchar(20), @nLastMasterCommandToDownload) + ''')'

							--insert into #remoteCommands (ymd, servername, ukey_local, databasename, tablename, commandString)
							--exec(@cSQLString)

							if @cUse = 'Primary'
							begin
								insert into #remoteCommands (ukey_local, ymd, databasename, tablename, commandString, servername)
								exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_returnCommands @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload
							end
							else
							begin
								insert into #remoteCommands (ukey_local, ymd, databasename, tablename, commandString, servername)
								exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_returnCommands @nLastMasterDownloadedCommand, @nLastMasterCommandToDownload
							end

							set @nRowCount = @@rowcount
						end

						if @bVerboseLogging = 1
							insert into synchronizerLog (logMessage) values (convert(varchar(20), @nRowCount) + ' COMMANDS downloaded')

                        set @nCounter = @nCounter + 1
                    end


                    if @nRowCount = @nRowCountExpected
                    begin
                        -- I recovered from an error

                        set @cErrorMessage = 'Synchronizer on ' + @@servername + ' recovered from an error. ' +
                            'Expected to download ' + isnull(convert(varchar(20), @nRowCountExpected), 'N/A') + ' commands from master ' + isnull(@cMasterServerName, 'N/A') + ' ' +
                            'between ' + isnull(convert(varchar(20), @nLastMasterDownloadedCommand), 'N/A') + ' and ' + isnull(convert(varchar(20), @nLastMasterCommandToDownload), 'N/A') + '. ' +
                            'but took ' + convert(varchar(20), @nCounter) + ' extra tries at ' + convert(varchar(20), getDate(), 120) + ' to get them. '

                        insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - download commands', @cErrorMessage)
                    end
                    else
                    if @nRowCount <> @nRowCountExpected
                    begin

                        -- I was unable to recover from an error

						-- if we attempted a BULK transfer and it did not work
						-- then do not attempt to retry
						if @nLastMasterCommandToDownload - @nLastMasterDownloadedCommand > @nCommandThreshold
							and @bIsSlowPipe = 1
						begin
							set @cErrorMessage = 'There is a problem with BULK TRANSFER of COMMANDS for the synchronizer on ' + @@servername + '. ' +
								'Expected to download ' + isnull(convert(varchar(20), @nRowCountExpected), 'N/A') + ' Commands from master ' + isnull(@cMasterServerName, 'N/A') + ' ' +
								'between ' + isnull(convert(varchar(20), @nLastMasterDownloadedCommand), 'N/A') + ' and ' + isnull(convert(varchar(20), @nLastMasterCommandToDownload), 'N/A') + '. ' +
								'but got ' + convert(varchar(20), @nRowCount) + ' at ' + convert(varchar(20), getDate(), 120) + '. '

							insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - BULK download Commands', @cErrorMessage)

							set @cSubject = 'Synchronizer stopping on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. There is a problem with BULK TRANSFER of COMMANDS. Initiate incident response.'

							exec dbo.pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cErrorMessage

							if not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
								insert into dm_settings (settingName) values ('SynchronizeStop')

							continue -- restart the WHILE loop, which will pick up the SynchronizeStop semaphore

							return
						end

                        set @cErrorMessage = 'There is a problem with the synchronizer on ' + @@servername + '. ' +
                            'Expected to download ' + isnull(convert(varchar(20), @nRowCountExpected), 'N/A') + ' local commands from master ' + isnull(@cMasterServerName, 'N/A') + ' ' +
                            'between ' + isnull(convert(varchar(20), @nLastMasterDownloadedCommand), 'N/A') + ' and ' + isnull(convert(varchar(20), @nLastMasterCommandToDownload), 'N/A') + '. ' +
                            'but got ' + convert(varchar(20), @nRowCount) + ' at ' + convert(varchar(20), getDate(), 120) + '. ' +
                            'I tried 5 times to recover the missing records, but was unable to do so. Continuing without the missing rows.'

                        insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - download commands', @cErrorMessage)
                        set @dLastError = getDate()

                    end
                end

				if @bVerboseLogging = 1
					insert into synchronizerLog (logMessage) values ('REMOTECOMMANDS and COMMANDS download complete.')


                delete from #remoteCommands where serverName = @@serverName

                -- here, it would be really bad to be pointing back on oneself, so check
                -- shouldn't be possible anymore, since we're clearing them out in the above step, and are expecting results from the local server.
                if exists (select top 1 servername from #remoteCommands where servername = @@servername)
                begin
                    set @cErrorMessage = 'Synchronize master for ' + @@servername + ' appears to be ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. This is very bad. '
                    insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

                    -- abort. this is bad.
                    return
                end

                -- this should not be possible anymore, but what the hell
                update #remoteCommands set serverName = @cMasterServerName where serverName = 'master'

                if exists (select top 1 servername from #remoteCommands where isnull(servername, '') <> @cMasterServerName)
                begin
                    set @cErrorMessage = 'Synchronize master for ' + @@servername + ' has changed at ' + convert(varchar(20), getDate(), 120) + '. This is very bad. '
                    insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

                    -- abort. this is bad.
                    return
                end

				set @nTimeRange = (select dateDiff(minute, min(ymd), max(ymd)) as numMinutes from #remoteCommands)
				set @nTimeRange = isnull(@nTimeRange, 0)

                -- if we are starting from scratch and have remoteCommands which say we've run before, then be very careful de-duplicating rows (or rows we have already applied and are so old they've been trimmed)
				-- or, if the incoming #remotecommands include more than 30 minutes worth of data, do this safety-check too
                if @nLastMasterDownloadedCommand = 0
					or @nTimeRange > 30
                begin
					insert into synchronizerLog (logMessage) values ('Working with a new MASTER or found more than 30 minutes of COMMANDS data')

                    if exists (select top 1 ukey from remoteCommands (nolock))
                    begin
                        -- remove any incoming remote commands which occur before commands from that same server we've already run
                        -- we do this because the incoming data may include rows we have trimmed
                        delete #remoteCommands
                            from #remoteCommands a
                            join (
                                select serverName, max(ymd) as ymd
                                    from remoteCommands (nolock)
                                    where isAppliedLocally = 1
                                    group by serverName
                                ) b on a.servername = b.servername
                                and a.ymd < b.ymd

						if @bVerboseLogging = 1
							insert into synchronizerLog (logMessage) values ('DEDUP of #REMOTECOMMANDS by SERVERNAME complete')
                    end
                end

                -- remove any incoming remoteCommands rows which we already have locally
                delete #remoteCommands
                    from #remoteCommands a
                    join remoteCommands b on a.servername = b.serverName
                        and a.ukey_local = b.ukey_local

                insert into remoteCommands (ymd, servername, ukey_local, databaseName, tableName, commandString)
                select ymd, servername, ukey_local, databaseName, tableName, commandString
                    from #remoteCommands

                --insert into remoteCommands (ymd, servername, ukey_local, databaseName, tableName, commandString)
                --select ymd, 'master', ukey, databaseName, tableName, commandString
                --  from [FEDERATIONMASTER.PRO].synchronize.dbo.commands
                --  where ukey > @nLastMasterDownloadedCommand
                --      and ukey <= @nLastMasterCommandToDownload

                set @nLastMasterDownloadedCommand = @nLastMasterCommandToDownload
            end try
            begin catch
                insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - download master', ERROR_MESSAGE())

                print 'something bad happened here'
                print error_message()
            end catch

            --**************************************************************************************************************************************
            --**************************************************************************************************************************************
            -- Compare system times between the two systems to ensure that transactions are sequenced correctly between multiple nodes
            if isnull(@dLastTimeCheck, '') = ''
                or dateDiff(second, @dLastTimeCheck, getDate()) > 60
            begin
                begin try
					if @cUse = 'Primary'
						set @nTimeOffsetMS = (select top 1 dateDiff(ms, getDate(), systemTime) from openquery([FEDERATIONMASTER.PRO], 'select getDate() as systemTime'))
					else
						set @nTimeOffsetMS = (select top 1 dateDiff(ms, getDate(), systemTime) from openquery([FEDERATIONMASTER2.PRO], 'select getDate() as systemTime'))

                    if abs(@nTimeOffsetMS) < 25
                        set @nTimeOffsetMS = 0
                end try
                begin catch
                    insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - time check', ERROR_MESSAGE())
                    set @nTimeOffsetMS = 0
                end catch

                set @dLastTimeCheck = getDate()
            end

            --**************************************************************************************************************************************
            --**************************************************************************************************************************************
            -- upload my commands


            if @bReadOnly = 0
            begin

				if @bVerboseLogging = 1
					insert into synchronizerLog (logMessage) values ('Uploding my COMMANDS.')

				-- this should be a normal upload of local commands
                set @dLastUpload = GETDATE()

                begin try

					set @nTimeRange = (
						select dateDiff(minute, min(ymd), max(ymd)) as numMinutes
							from commands (nolock)
							where ukey > @nLastUploadedCommand
								and ukey <= @nLastCommandToUpload
						)
					set @nTimeRange = isnull(@nTimeRange, 0)

					if @nTimeRange > @nMaxUploadMinutes
						and (@nLastCommandToUpload - @nLastUploadedCommand) > 10
					begin
						-- ABORT
						insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - upload', 'I am attempting to upload ' + convert(varchar(20), @nTimeRange) + ' minutes of commands to FEDMASTER. Hard stop of Synchronizer. Panic now.')
						insert into synchronizerLog (logMessage) values ('I am attempting to upload ' + convert(varchar(20), @nTimeRange) + ' minutes of commands to FEDMASTER')

						if not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
							insert into dm_settings (settingName) values ('SynchronizeStop')
					end

					set @nRowCountExpected = @nLastCommandToUpload - @nLastUploadedCommand
					set @nRowCount = (select count(*) from commands (nolock) where ukey > @nLastUploadedCommand and ukey <= @nLastCommandToUpload)

					if @nRowCount <> @nRowCountExpected and isnull(@nLastUploadedCommand,0) <> 0 and isnull(@nLastCommandToUpload,0) <> 0
					begin
						-- here, we don't seem to have committed rows .. loop once or twice
						-- but if these rows start to get old, punt and push them up anyway

						set @nCounter = 0
						set @nRowCount = 0

						--counter is currently set to 1 so there is a MAX 1 sec wait.
						while @nCounter <= 1
							and @nRowCount <> @nRowCountExpected
						begin
							waitfor delay '00:00:00:500'
							set @nRowCount = (select count(*) from commands (nolock) where ukey > @nLastUploadedCommand and ukey <= @nLastCommandToUpload)
							set @nCounter = @nCounter + 1
						end

						if @nRowCount <> @nRowCountExpected
						begin
							set @nNumCommands = @nRowCountExpected - @nRowCount

							insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - upload', 'I have NOT recovered from an error uploading local COMMANDS to FEDMASTER. There IS a '+ convert(varchar(20), @nNumCommands)  + ' command gap in COMMANDS. If you have received this alert multiple times or there is a large gap, please notify the SQL Team.')
							insert into synchronizerLog (logMessage) values ('I have NOT recovered from an error uploading local COMMANDS to FEDMASTER. There IS a '+ convert(varchar(20), @nNumCommands)  + ' command gap in local COMMANDS to upload.')
						end

					end

					if @cUse = 'Primary'
					begin
						insert into [FEDERATIONMASTER.PRO].synchronize.dbo.remoteCommands (ymd, servername, ukey_local, databaseName, tableName, commandString)
						select dateadd(ms, @nTimeOffsetMS, ymd), @@SERVERNAME, ukey, databaseName, tableName, commandString
							from commands (nolock)
							where ukey > @nLastUploadedCommand
								and ukey <= @nLastCommandToUpload
					end
					else
					begin
						insert into [FEDERATIONMASTER2.PRO].synchronize.dbo.remoteCommands (ymd, servername, ukey_local, databaseName, tableName, commandString)
						select dateadd(ms, @nTimeOffsetMS, ymd), @@SERVERNAME, ukey, databaseName, tableName, commandString
							from commands (nolock)
							where ukey > @nLastUploadedCommand
								and ukey <= @nLastCommandToUpload
					end

                    set @nLastUploadedCommand = @nLastCommandToUpload
                end try
                begin catch
                    insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - upload', ERROR_MESSAGE())

                    print 'something bad happened here'
                    print error_message()
                end catch
            end

			if @bVerboseLogging = 1
				insert into synchronizerLog (logMessage) values ('Uploading my COMMANDS complete.')

        end


        -- try to apply new remote commands
        set @nUkeyCommand = 0
        truncate table #commands

        if @bIsSlave = 1
        begin
			-- if loop zero, look for any transactions which occurred on the origin server before the backup date, but were applied on fedmaster after the backup date
			if @bFirstLoop = 1
			begin
				create table #ukeylist (databasename varchar(500), tablename varchar(500), ukey_local bigint)

				-- be absolutely sure we're starting a fresh re-seed
				if (select count(*) from remoteCommands where isAppliedLocally = 1) = 0
				begin

					declare @databaselist table (databasename varchar(500))
					declare @dDatabaseBackupDate dateTime

					set @cDatabasename = ''

					insert into @databaselist (databasename)
					select distinct databasename from remoteCommands (nolock)

					-- loop through each table in remoteCommands
					while exists (select top 1 databasename from @databaselist where databasename > @cDatabaseName)
					begin
						-- run an openquery on fedmaster to return any UKEY values which fall between this window
						select top 1 @cDatabaseName = databasename from @databaselist where databasename > @cDatabaseName order by databasename

						set @dDatabaseBackupDate = (select top 1 lastBackupDate from @databaseDates where databaseName = @cDatabaseName)

						if @cUse = 'Primary'
							set @cSQLString = 'select * from openquery([federationmaster.pro], ''select databasename, tablename, ukey_local from synchronize.dbo.remotecommands (nolock) where databasename = ''''' + @cDatabaseName + ''''' and ymd < ''''' + convert(varchar(20), @dDatabaseBackupDate, 120) + ''''' and appliedDate > ''''' + convert(varchar(20), @dDatabaseBackupDate, 120) + ''''''')'
						else
							set @cSQLString = 'select * from openquery([federationmaster2.pro], ''select databasename, tablename, ukey_local from synchronize.dbo.remotecommands (nolock) where databasename = ''''' + @cDatabaseName + ''''' and ymd < ''''' + convert(varchar(20), @dDatabaseBackupDate, 120) + ''''' and appliedDate > ''''' + convert(varchar(20), @dDatabaseBackupDate, 120) + ''''''')'

						if @bVerboseLogging = 1
							insert into synchronizerLog (logMessage) values (@cSQLString)

						insert into #ukeylist (databasename, tablename, ukey_local)
						exec sp_executeSQL @cSQLString

						set @nRowCount = @@ROWCOUNT

						if @bVerboseLogging = 1
							insert into synchronizerLog (logMessage) values ('Applying ' + convert(varchar(20), @nRowCount) + ' additional COMMANDS for ' + @cDatabaseName + ' which fell between backup / applied.')
					end
				end

				insert into #commands (databaseName, tableName, ukey_original, commandString)
				select a.databasename, a.tablename, a.ukey, a.commandString
					from remoteCommands a (nolock)
					left outer join @databaseDates b on a.databaseName = b.databaseName
					left outer join #ukeylist c on a.databasename = c.databasename
						and a.tablename = c.tablename
						and a.ukey_local = c.ukey_local
					where a.isAppliedLocally = 0
						and a.serverName <> @@servername
						and (
							a.ymd > b.lastBackupDate
							or c.databasename is not null
							)
					order by a.ymd, a.servername, a.ukey_local

				drop table #ukeylist
			end
			else
			begin
				insert into #commands (databaseName, tableName, ukey_original, commandString)
				select a.databasename, a.tablename, a.ukey, a.commandString
					from remoteCommands a (nolock)
					join @databaseDates b on a.databaseName = b.databaseName
						and a.ymd > b.lastBackupDate
					where isAppliedLocally = 0
						and a.serverName <> @@servername
					order by a.ymd, a.servername, a.ukey_local
			end
        end
        else
        begin
            -- if this is MASTER, then no need to care about database backup date
            insert into #commands (databaseName, tableName, ukey_original, commandString)
            select a.databasename, a.tablename, a.ukey, a.commandString
                from remoteCommands a (nolock)
                where isAppliedLocally = 0
                    and a.serverName <> @@servername
                order by a.ymd, a.servername, a.ukey_local
        end

		if @bVerboseLogging = 1
			insert into synchronizerLog (logMessage) values ('Applying ' + convert(varchar(20), (select count(*) from #commands)) + ' COMMANDS.')


--select * from #commands
--return

        while exists (select top 1 ukey from #commands where ukey > @nUkeyCommand)
        begin
            select top 1
                @nUkeyCommand = ukey,
                @cCommandString = commandString,
                @nUkeyOriginal = ukey_original,
                @cDatabaseName = databaseName,
                @cTableName = tableName
                from #commands
                where ukey > @nUkeyCommand
                order by ukey

--          print @cCommandString

            --if not exists (select top 1 dbid from master..sysdatabases where name = @cDatabaseName)
            --begin
            --  -- this database does not exist in the target system

            --  continue
            --end

            begin try
--              begin transaction newCommand
                    -- need to disable trigger
                    --set @cSQLString = 'disable trigger trg_' + @cTableName + '_sync on ' + @cDatabaseName + '.' + @cTableName
                    --exec sp_executeSQL(@cSQLString)

                   	SET CONTEXT_INFO 0x01

                    --print substring(@cCommandString, 1, 8000)
                    --print substring(@cCommandString, 8001, 8000)
                    --print substring(@cCommandString, 16001, 8000)

                    exec sp_executeSQL @cCommandString

                    set @nRowCount = @@ROWCOUNT

                    if @nRowCount > 1
                    begin
--                      rollback transaction newCommand

                        insert into remoteCommandErrors (ymd, servername, ukey_local, databasename, tablename, commandstring, errorstring)
                        select top 1 ymd, servername, ukey_local, databasename, tablename, commandstring, convert(varchar(20), @nRowCount) + ' rows affected by update'
                            from remoteCommands (nolock)
                            where ukey = @nUkeyOriginal

--                      delete from remoteCommands where ukey = @nUkeyOriginal

--                      insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - apply', ERROR_MESSAGE())
                    end

                    if @cCommandString like 'update %' and @nRowCount = 0
                    begin
                        insert into remoteCommandErrors (ymd, servername, ukey_local, databasename, tablename, commandstring, errorstring)
                        select top 1 ymd, servername, ukey_local, databasename, tablename, commandstring, 'Updated 0 records'
                            from remoteCommands (nolock)
                            where ukey = @nUkeyOriginal

--                      insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - apply, update', ERROR_MESSAGE())
                    end

                update remoteCommands set isAppliedLocally = 1, rowsAffected = @nRowCount, appliedDate = getDate() where ukey = @nUkeyOriginal

				set @nNumApplyErrors = 0
            end try
            begin catch
				set @nNumApplyErrors = @nNumApplyErrors + 1

				set @cErrorMessage = error_message()

                insert into remoteCommandErrors (ymd, servername, ukey_local, databasename, tablename, commandstring, errorstring)
                select top 1 ymd, servername, ukey_local, databasename, tablename, commandstring, @cErrorMessage
                    from remoteCommands (nolock)
                    where ukey = @nUkeyOriginal

                if @cErrorMessage not like '%invalid object name%'
                    insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands - apply', @cErrorMessage)

                -- instead of deleting the row, leave it in place and mark it as applied (so we don't download it again in the next cycle, or during reconciliation)
				update remoteCommands set isAppliedLocally = 1, rowsAffected = -99, appliedDate = getDate() where ukey = @nUkeyOriginal
				--delete from remoteCommands where ukey = @nUkeyOriginal

				if @nNumApplyErrors > 5
				begin
                    set @cSubject = 'Synchronizer stopping on ' + @@servername + ' at ' + convert(varchar(20), getDate(), 120) + '. Experienced ' + convert(varchar(20), @nNumApplyErrors) + ' sequential errors applying commands. Initiate incident response.'

                    set @cErrorMessage = 'There was a severe error with the synchronizer. ' +
                        'Experienced ' + convert(varchar(20), @nNumApplyErrors) + ' sequential errors applying commands. Safety tripped. Stopping Synchronizer. '

                    exec dbo.pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cErrorMessage

					--set @cErrorMessage = 'Experienced ' + convert(varchar(20), @nNumApplyErrors) + ' sequential errors applying commands. Safety tripped. Stopping Synchronizer. Initiate incident response.'
					--insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_synchronizeCommands', @cErrorMessage)

					if not exists (select settingValue from dm_settings where settingName = 'SynchronizeStop')
						insert into dm_settings (settingName) values ('SynchronizeStop')

					continue -- restart the WHILE loop, which will pick up the SynchronizeStop semaphore
				end
            end catch

--          commit
        end

        truncate table #commands

        -- update the semaphore table
        update commandSynch
            set lastDownload = @dLastDownload,
                lastMasterDownload = @dLastMasterDownload,
                lastUpload = @dLastUpload,
                lastMasterDownloadedCommand = @nLastMasterDownloadedCommand,
                lastDownloadedCommand = @nLastDownloadedCommand,
                lastUploadedCommand = @nLastUploadedCommand

        -- changed on 2014-02-19 from 2 seconds to 1 second
        -- changed on 2014-07-31 from 1 seconds to 1/2 second
        -- changed on 2015-03-26 from 1/2 second to 250ms
        -- wait one seconds
        waitfor delay '00:00:00:075'

		set @nLoopCounter = @nLoopCounter + 1
		set @bFirstLoop = 0
    end

    drop table #commands
	drop table #output
end
GO
