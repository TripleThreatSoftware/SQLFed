-- ================================================================================================
-- Synchronize.dbo.pr_sync_trigger
--
-- Called by the INSERT/UPDATE/DELETE trigger on every federated table (see
-- templates/trg_TABLENAME_sync.sql). Reads #inserted and #deleted and builds the INSERT, UPDATE or
-- DELETE statement that reproduces the change on other nodes, writing it to COMMANDS.COMMANDSTRING.
-- The same code serves every table. Parameters: database name, table name, and whether the table
-- needs IDENTITY_INSERT. Federated tables need a syncGUID column (default NEWID()).
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_sync_trigger]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE procedure [dbo].[pr_sync_trigger] (@cDatabaseName varchar(100), @cTableName varchar(100), @bIdentityInsert bit = 0)
as
begin
	-- select top 10 * from messagesSent
	declare @cSQLString nvarchar(4000)
	declare @cLongSQLString nvarchar(max)

	-- this will be set by the trigger synchronization stored procedure
	-- when it is set, we are applying a remote change that we do not want logged as a local command
	if CONTEXT_INFO() = 0x01
		return

	set nocount on

	--declare @cTableName varchar(100)
	--declare @cDatabaseName varchar(100)
	--set @cDatabaseName = 'YourDatabase'
	--set @cTableName = 'YourTable'

	-- we want to avoid the insert into .. exec cost where possible, so we've got these hard-coded database names covered
	-- any other new ones which roll in later will get caught by the dynamic code, and can be added to the hard-coded block as needed
	declare @fields table (fieldName varchar(100), fieldType varchar(100))

	-- To avoid the INSERT..EXEC cost on your busiest databases, you can add a hard-coded block per database:
	--	if @cDatabaseName = 'YourDatabase'
	--	begin
	--		insert into @fields
	--		select b.name, c.name
	--			from YourDatabase.dbo.sysobjects a
	--			join YourDatabase.dbo.syscolumns b on a.id = b.id
	--			join sys.types c on b.xtype = c.system_type_id
	--			where a.xtype = 'U' and a.name = @cTableName
	--	end
	-- and then skip the dynamic lookup below for those databases.

	if not exists (select top 1 fieldName from @fields)
	begin
		set @cSQLString = '
		select b.name, c.name
			from ' + @cDatabaseName + '.dbo.sysobjects a
			join ' + @cDatabaseName + '.dbo.syscolumns b on a.id = b.id
			join sys.types c on b.xtype = c.system_type_id
			where a.xtype = ''U''
				and a.name = ''' + @cTableName + ''''

		insert into @fields
		exec sp_executeSQL @cSQLString
	end

	if exists (select top 1 fieldName from @fields where fieldName = 'syncGUID')
	begin
		declare @nNumInserted bit
		set @nNumInserted = 0
		declare @nNumDeleted bit
		set @nNumDeleted = 0
		set @nNumInserted = (select count(*) from #inserted)
		set @nNumDeleted = (select count(*) from #deleted)
		--if exists (select top 1 ukey from #inserted)
		--	set @bHasInserted = 1

		--if exists (select top 1 ukey from #deleted)
		--	set @bHasDeleted = 1

		if @nNumInserted > 0 and @nNumDeleted > 0
--		if @bHasDeleted = 1 and @bHasInserted = 1
		begin
			--********************************************************************************************************************
			--********************************************************************************************************************
			-- UPDATE
			set @cLongSQLString = 'insert into synchronize.dbo.commands (databaseName, tableName, commandString) ' +
				'select ''' + @cDatabaseName + ''', ''' + @cTableName + ''', ''update ' + @cDatabaseName + '.dbo.' + @cTableName + ' set '

			select @cLongSQLString = @cLongSQLString + '[' + fieldName + '] = ' +
					case
						when fieldType in ('nvarchar', 'uniqueidentifier', 'varchar') then ''' + isnull('''''''' + dbo.fn_sqlsafe(a.[' + fieldName + ']) + '''''''', ''null'') + '', '
						when fieldType in ('bigint', 'bit', 'decimal', 'int') then ''' + isnull(CONVERT(varchar(20), a.[' + fieldName + ']), ''null'') + '', '
						when fieldType in ('datetime') then ''' + isnull('''''''' + CONVERT(varchar(20), a.[' + fieldName + '], 120) + '''''''', ''null'') + '', '
						else '' end
				from @fields
				where fieldType in ('bigint', 'bit', 'datetime', 'decimal', 'int', 'nvarchar', 'uniqueidentifier', 'varchar')
					and fieldName not in ('ukey', 'syncguid')

			if RIGHT(@cLongSQLString, 2) = ', '
				set @cLongSQLString = LEFT(@cLongSQLString, len(@cLongSQLString) - 1)

			set @cLongSQLString = @cLongSQLString + ' where syncGUID = '''''' + convert(varchar(100), a.syncGUID) + '''''''''

			set @cLongSQLString = @cLongSQLString + '
				from #inserted a
				join #deleted b on a.ukey = b.ukey'

			--print substring(@cLongSQLString, 1, 4000)
			--print substring(@cLongSQLString, 4001, 4000)
			--print substring(@cLongSQLString, 8001, 4000)
			--print substring(@cLongSQLString, 12001, 4000)
			--print substring(@cLongSQLString, 16001, 4000)
			begin try
				exec sp_executeSQL @cLongSQLString
			end try
			begin catch
				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_sync_trigger - update', ERROR_MESSAGE())
			end catch
		end

		--********************************************************************************************************************
		--********************************************************************************************************************
		-- INSERT
		set @cLongSQLString = '
		insert into synchronize.dbo.commands (databaseName, tableName, commandString)
		select ''' + @cDatabaseName + ''', ''' + @cTableName + ''', ''' + case when @bIdentityInsert = 1 then 'set identity_insert ' + @cDatabaseName + '.dbo.' + @cTableName + ' on
 ' else '' end + 'insert into ' + @cDatabaseName + '.dbo.' + @cTableName + ' ( '

		select @cLongSQLString = @cLongSQLString + '[' + fieldName + '], '
			from @fields
			where fieldType in ('bigint', 'bit', 'datetime', 'decimal', 'int', 'nvarchar', 'uniqueidentifier', 'varchar')
				and (fieldName <> 'ukey' or @bIdentityInsert = 1)

		if RIGHT(@cLongSQLString, 2) = ', '
			set @cLongSQLString = LEFT(@cLongSQLString, len(@cLongSQLString) - 1)

		set @cLongSQLString = @cLongSQLString + ') values ('

		select @cLongSQLString = @cLongSQLString +
				case
					when fieldType in ('nvarchar', 'uniqueidentifier', 'varchar') then ''' + isnull('''''''' + dbo.fn_sqlsafe(a.[' + fieldName + ']) + '''''''', ''null'') + '', '
					when fieldType in ('bigint', 'bit', 'decimal', 'int') then ''' + isnull(CONVERT(varchar(20), a.[' + fieldName + ']), ''null'') + '', '
					when fieldType in ('datetime') then ''' + isnull('''''''' + CONVERT(varchar(20), a.[' + fieldName + '], 120) + '''''''', ''null'') + '', '
					else '' end
			from @fields
			where fieldType in ('bigint', 'bit', 'datetime', 'decimal', 'int', 'nvarchar', 'uniqueidentifier', 'varchar')
				and (fieldName <> 'ukey' or @bIdentityInsert = 1)

		if RIGHT(@cLongSQLString, 2) = ', '
			set @cLongSQLString = LEFT(@cLongSQLString, len(@cLongSQLString) - 1)

		set @cLongSQLString = @cLongSQLString + ') ' + case when @bIdentityInsert = 1 then '
set identity_insert ' + @cDatabaseName + '.dbo.' + @cTableName + ' off' else '' end + ''''

		set @cLongSQLString = @cLongSQLString + '
			from #inserted a
			left outer join #deleted b on a.ukey = b.ukey
			where b.ukey is null'


		--print substring(@cLongSQLString, 1, 4000)
		--print substring(@cLongSQLString, 4001, 4000)
		--print substring(@cLongSQLString, 8001, 4000)
		--print substring(@cLongSQLString, 12001, 4000)
		--print substring(@cLongSQLString, 16001, 4000)
		begin try
			exec sp_executeSQL @cLongSQLString
		end try
		begin catch
			insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_sync_trigger - insert', ERROR_MESSAGE())
		end catch

		--********************************************************************************************************************
		--********************************************************************************************************************
		-- DELETE
		set @cLongSQLString = '
		insert into synchronize.dbo.commands (databaseName, tableName, commandString)
		select ''' + @cDatabaseName + ''', ''' + @cTableName + ''', ''delete from ' + @cDatabaseName + '.dbo.' + @cTableName + ' where syncGUID = '''''' + convert(varchar(100), a.syncGUID) + ''''''''
			from #deleted a
			left outer join #inserted b on a.ukey = b.ukey
			where b.ukey is null'


		--print substring(@cLongSQLString, 1, 4000)
		--print substring(@cLongSQLString, 4001, 4000)
		--print substring(@cLongSQLString, 8001, 4000)
		--print substring(@cLongSQLString, 12001, 4000)
		--print substring(@cLongSQLString, 16001, 4000)
		begin try
			exec sp_executeSQL @cLongSQLString
		end try
		begin catch
			insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_sync_trigger - delete', ERROR_MESSAGE())
		end catch
	end

end
GO
