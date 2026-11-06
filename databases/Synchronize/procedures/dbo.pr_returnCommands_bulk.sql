-- ================================================================================================
-- Synchronize.dbo.pr_returnCommands_bulk
--
-- As pr_returnCommands, for large backlogs: writes the rows to a BCP file and sends it to the node,
-- which loads it.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_returnCommands_bulk]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
-- exec pr_returnCommands_bulk 346545877, 346555876, 'fileserver.example.com', 'AMS-SQL-100'
-- select top 10000 * from commands order by ukey desc
CREATE procedure [dbo].[pr_returnCommands_bulk] (@nGreaterThan bigint, @nLessThanOrEqualTo bigint, @cTargetFileServer varchar(500), @cTargetSQLServer varchar(500))
as
begin
	declare @cSQLString nvarchar(4000)
	declare @cFileName varchar(500)

	insert into synchronizerLog (logMessage) values ('pr_returnCommands_bulk called for ' + @cTargetSQLServer + ' / ' + @cTargetFileServer)

	set @cFileName = 'c:\shared\commands_' + @cTargetSQLServer + '.bcp'

	create table #output (widestring varchar(max))

	-- ********************************************************************************************************************************************
	-- ********************************************************************************************************************************************

	set @cSQLString = 'del ' + @cFileName
	insert into #output
	exec xp_cmdshell @cSQLString

	set @cSQLString = 'bcp "select ukey, ymd, databaseName, tableName, commandString, @@servername as servername from synchronize.dbo.commands (nolock) where ukey > ' + convert(varchar(20), @nGreaterThan) + ' and ukey <= ' + convert(varchar(20), @nLessThanOrEqualTo) + '" queryout "' + @cFileName + '" -N -S -T'
	insert into #output
	exec xp_cmdshell @cSQLString

	insert into synchronizerLog (logMessage)
	select widestring from #output


	-- if using a remote server to do the UFTP sending, then swap @cFileName to a valid UNC path
	set @cFileName = '\\' + @@servername + '\shared\commands_' + @cTargetSQLServer + '.bcp'
	--exec web22.synchronize.dbo.pr_sendFile_uftp @cTargetFileServer, @cFileName

	-- Send locally
	exec synchronize.dbo.pr_sendFile_uftp @cTargetFileServer, @cFileName

	drop table #output
end
GO
