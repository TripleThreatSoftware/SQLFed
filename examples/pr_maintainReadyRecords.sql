-- ================================================================================================
-- Synchronize.dbo.pr_maintainReadyRecords
--
-- EXAMPLE, not installed. Runs on FedMaster to keep a supply of pre-created 'ready records' for
-- each node, sized from each node's record creation in the last hour (at least 100, at most 5,000
-- per run). Nodes claim these in pr_federate_<table>_create instead of calling FedMaster, so new
-- rows with centrally generated identities can be created locally even when FedMaster is slow or
-- far away. Written for the users table in pr_federate_users_create; adapt it for your own tables.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_maintainReadyRecords]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
CREATE procedure [dbo].[pr_maintainReadyRecords]
as
begin
	set nocount on

	if (select top 1 settingValue from dm_settings where settingName = 'Federation') <> 'Master'
		return

	if object_id('tempdb..#readyrecordsneeded') is not null
		drop table #readyrecordsneeded

	if object_id('tempdb..#readyrecordsexisting') is not null
		drop table #readyrecordsexisting

	-- ***************************************************************************************************************************************
	-- ***************************************************************************************************************************************
	-- this will count or apply to fedmaster as we are only looking at remotecommands
	select servername, tableName, count(*) as numRecords, identity(int) as ukey
		into #readyrecordsneeded
		from remoteCommands (nolock)
		where ymd >= dateadd(hour, -1, getDate())
			and tableName in ('users')
		group by servername, tableName

	-- ***************************************************************************************************************************************
	-- ***************************************************************************************************************************************

	create table #readyrecordsexisting (tableName varchar(100), servername varchar(100), numRecords int)

	insert into #readyrecordsexisting
	select 'users', substring(machineID, charindex('_', machineID) + 1, 50) as servername, count(*) as numRecords
		from users (nolock)
		where machineID like 'ReadyRecord%'
			and ukey_website = -1
		group by substring(machineID, charindex('_', machineID) + 1, 50)

	-- ***************************************************************************************************************************************
	-- ***************************************************************************************************************************************

	declare @cServerName varchar(100)
	declare @cTableName varchar(100)
	declare @nCounter int
	declare @nRecordsNeeded int
	declare @nRecordsExisting int
	declare @nRecordsToCreate int
	declare @cErrorMessage varchar(8000)
	declare @nUkey int

	set @nUkey = 0

	while exists (select top 1 ukey from #readyrecordsneeded where ukey > @nUkey)
	begin
		select top 1
			@nUkey = ukey,
			@cServerName = servername,
			@cTableName = tableName,
			@nRecordsNeeded = numRecords
			from #readyrecordsneeded
			where ukey > @nUkey
			order by ukey

		set @nRecordsExisting = (select top 1 numRecords from #readyrecordsexisting where servername = @cServerName and tableName = @cTableName)
		set @nRecordsExisting = isnull(@nRecordsExisting, 0)

		set @nCounter = 0

		-- make sure each node has at least 100 ready records
		if @nRecordsNeeded < 100
			set @nRecordsNeeded = 100

		set @nRecordsToCreate = (@nRecordsNeeded - @nRecordsExisting)

		if @nRecordsToCreate > 5000
		begin
			set @cErrorMessage = convert(varchar(20), @nRecordsToCreate) + ' ' + @cTableName + ' table records to create for ' + @cServerName
			print @cErrorMessage

			insert into errormessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_maintainReadyRecords', @cErrorMessage)
			set @nRecordsToCreate = 5000
		end

		if @nRecordsToCreate < 0
			set @nRecordsToCreate = 0

		print convert(varchar(20), @nRecordsToCreate) + ' records needed for ' + @cServerName + '.' + @cTableName

		while @nCounter < @nRecordsToCreate
		begin
			if @cTableName = 'USERS'
				insert into users (machineID, ukey_website) values ('ReadyRecord_' + @cServerName, -1)

			set @nCounter = @nCounter + 1

			-- every 50 records, pause for a tic
			if @nCounter % 50 = 0
				waitfor delay '00:00:00:250'
		end

		print convert(varchar(20), @nCounter) + ' records created for ' + @cServerName + '.' + @cTableName

	end
end
GO
