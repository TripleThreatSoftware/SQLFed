-- ================================================================================================
-- Synchronize.dbo.pr_federate_users_create
--
-- EXAMPLE, not installed. Central identity generation for a federated table, from a production
-- SQLFed deployment. It assumes a federated table named users (with machineID, ukey_website and
-- securityZone columns) reachable from the Synchronize database, and an errorMessages table. On
-- FedMaster it inserts the row locally. On other nodes it first claims a pre-created 'ready record'
-- (see pr_maintainReadyRecords), using sp_getapplock so two callers can't claim the same row; if
-- none is available it asks FedMaster to create the row through the FederationMaster linked server
-- and waits for the new row to arrive locally. Copy it as pr_federate_<yourtable>_create and adapt
-- the table and column names.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_federate_users_create]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE procedure [dbo].[pr_federate_users_create] (@cMachineID varchar(100), @nUkeyWebsite int, @nUkeyUser bigint OUTPUT)
as
begin
    declare @cFederation varchar(100)
	declare @cFedMasterUse varchar(100)
	declare @cUse varchar(100)
	declare @nRowCount int
	declare @cKeyName varchar(500)
	declare @nCounter bigint
	declare @nUkeyUserReadyRecord bigint
	declare @nResult int
	declare @cMachineIDReady varchar(500)
	declare @dStartTime dateTime
	declare @bVerbose bit
	set @bVerbose = 0
	declare @cSecurityZone varchar(5)
	declare @dStartDate dateTime
	set @dStartDate = getDate()
	--*****************************************************************************************************************
	--*****************************************************************************************************************
	-- decide if we are using PRIMARY or SECONDARY FedMaster

	if not exists (select top 1 settingValue from dm_settings where settingName = 'FederationUse')
		insert into dm_settings (settingName, settingValue) values ('FederationUse', 'Primary')

	set @cUse = (select top 1 settingValue from dm_settings where settingName = 'FederationUse')
	if isnull(@cUse, '') = ''
		set @cUse = 'Primary'

	--*****************************************************************************************************************
	--*****************************************************************************************************************

    declare @cCurrentServer varchar(100)

    set @cCurrentServer = (select @@serverName)
    declare @cCurrentFederationMaster varchar(100)

	set @cCurrentFederationMaster = (select top 1 settingValue from dm_settings where settingName = 'FederationMasterServerName')


    if not exists (select top 1 settingValue from dm_settings where settingName = 'Federation')
    begin
        if @cCurrentServer = @cCurrentFederationMaster
            insert into dm_settings (settingName, settingValue) values ('Federation', 'Master')
        else
            insert into dm_settings (settingName, settingValue) values ('Federation', 'Slave')
    end

    set @cFederation = (select top 1 settingValue from dm_settings where settingName = 'Federation')

	-- this is a safety, in case roles change and this sproc fires during the mid-cycle time
	if @cCurrentFederationMaster = @@servername and @cFederation <> 'Master'
	begin
		set @cFederation = 'Master'
	end

    if @cFederation = 'Master'
    begin
        -- here, we add a local record and no funny business

		if @bVerbose = 1
			print 'In Master'

		set @cMachineID = isnull(@cMachineID, '')

		-- though, we do want to check to be sure the record is not already present. if it is, then don't add another one
		set @nUkeyUser = (select top 1 ukey from users (nolock) where machineID = @cMachineID order by ukey)

		if isnull(@nUkeyUser, 0) = 0
		begin
			insert into users (machineID, ukey_website, securityZone) values (@cMachineID, @nUkeyWebsite, @cSecurityZone)

			set @nUkeyUser = SCOPE_IDENTITY()
		end

    end
    else
    begin
        -- here, we are not FedMaster and need some fancy footwork

		-- ******************************************************************************************************************************************
		-- ******************************************************************************************************************************************
		-- first, attempt to use the local cache of "ready" records
		declare @readyrecords table (ukey_user bigint, score int)

		set @cMachineIDReady = 'ReadyRecord_' + @@servername

		insert into @readyrecords (ukey_user)
		select top 25 ukey from users (nolock) where machineID = @cMachineIDReady

		set @nRowCount = @@rowcount

		if @bVerbose = 1
		begin
			print convert(varchar(20), @nRowCount) + ' ReadyRecords found.'
		end

		if @nRowCount > 0
		begin
			--if @nRowCount > 250
			--	delete from @readyrecords where not ukey_user in (select top 250 ukey_user from @readyrecords)

			set @nCounter = 0

			select top 1
				@nCounter = ukey_user
				from @readyrecords
				option (keep plan)

			-- grab one of the ready records randomly, to minimize the chances of overlapping calls fighting for the same record
			while isnull(@nCounter, 0) > 0
			begin
				update @readyrecords
					set score = convert(int, rand() * 100)
					where ukey_user = @nCounter

				set @nCounter = null

				select top 1
					@nCounter = ukey_user
					from @readyrecords
					where score is null
					option (keep plan)
			end

			set @nUkeyUserReadyRecord = (select top 1 ukey_user from @readyrecords where score = (select min(score) from @readyrecords))

			set @cKeyName = 'FederationReadyRecordClaim_USERS' + convert(varchar(20), @nUkeyUserReadyRecord)

			begin transaction
				if @bVerbose = 1
					print 'Found ReadyRecord # ' + convert(varchar(20), @nUkeyUserReadyRecord) + '. Attempting to claim.'

				-- use SQL's locking engine to ensure I'm the only one claiming it
				exec @nResult = sp_getapplock @Resource = @cKeyName, @Lockmode = 'Exclusive', @LockTimeout = 0

				if @nResult >= 0
				begin
					-- grab it, if it is still available to me
					update users with (rowlock)
						set machineID = @cMachineID, ukey_website = @nUkeyWebsite, securityZone = @cSecurityZone
						where ukey = @nUkeyUserReadyRecord
							and machineID = @cMachineIDReady

					-- note that we can't just check @@rowcount because Synchronizer happens and we may get a funny result back from the table actions in the trigger

					EXEC sp_releaseapplock @Resource = @cKeyName
				end
			commit transaction

			-- now that all that has (maybe) been done, see if we can find that newly claimed record
			set @nUkeyUser = (select top 1 ukey from users (nolock) where machineID = @cMachineID order by ukey)

			if @bVerbose = 1
				print 'Claimed ReadyRecord # ' + convert(varchar(20), @nUkeyUser) + '.'
		end

		-- ******************************************************************************************************************************************
		-- ******************************************************************************************************************************************
		-- if that does not work, then go up to FedMaster and get a single
		if isnull(@nUkeyUser, 0) = 0
		begin
			if @bVerbose = 1
				print 'Requesting a USERS record from FEDMASTERMASTER'

			begin try

				if @cUse = 'Primary'
					exec [FEDERATIONMASTER.PRO].synchronize.dbo.pr_federate_users_create @cMachineID, @nUkeyWebsite, @nUkeyUser output
				else
					exec [FEDERATIONMASTER2.PRO].synchronize.dbo.pr_federate_users_create @cMachineID, @nUkeyWebsite, @nUkeyUser output

			end try
			begin catch
				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_federate_users_create', ERROR_MESSAGE())
			end catch

			waitfor delay '00:00:00:025'

			-- then, we wait for the remote record to pull down
			-- max wait time should be 20 seconds
			set @nCounter = 0
			set @dStartTime = getDate()

			while @nCounter <= 500 -- this is just a safety
				and dateDiff(second, @dStartTime, getDate()) <= 45  -- this is the actual wait time
				and not exists (select top 1 ukey from users (nolock) where ukey = @nUkeyUser) -- this tells us when the record we're waiting on shows up
			begin
				waitfor delay '00:00:00:25'
				set @nCounter = @nCounter + 1
			end



			if @bVerbose = 1
				print convert(varchar(20), @nCounter) + ' loops required to get record from FEDMASTER'

			if not exists (select top 1 ukey from users (nolock) where ukey = @nUkeyUser)
			begin
				declare @cSubject varchar(500)
				set @cSubject = 'User record #' + isnull(convert(varchar(20), @nUkeyUser), 'N/A') + ' was not downloaded from MASTER in time. I waited ' + convert(varchar(20), dateDiff(second, @dStartTime, getDate())) + ' seconds.'

				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_federate_users_create', @cSubject)
			end
			else
			begin
				update users set securityZone = @cSecurityZone where ukey = @nUkeyUser and ISNULL(securityZone, '')<>@cSecurityZone
			end
		end

    end

end
GO
