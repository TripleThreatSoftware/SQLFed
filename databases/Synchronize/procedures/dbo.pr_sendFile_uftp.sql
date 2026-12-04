-- ================================================================================================
-- Synchronize.dbo.pr_sendFile_uftp
--
-- Internal: sends a BCP file from FedMaster to a node over UFTP when there are many commands to
-- apply (used for nodes marked Is Slow Pipe).
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_sendFile_uftp]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
-- exec master..xp_cmdshell 'dir \\web22\shared'
-- select top 100 * from errorMessages
-- exec pr_sendFile_uftp 'fileserver.example.com', 'c:\shared\remoteCommands_AMS-SQL-100'
CREATE procedure [dbo].[pr_sendFile_uftp] (@cTargetFileserver varchar(500), @cFileName varchar(500))
as
begin
	declare @cSQLString nvarchar(4000)
	declare @nCounter int
	set @nCounter = 1
	declare @bFailed bit
	set @bFailed = 0
	insert into synchronizerLog (logMessage) values ('pr_sendFile_uftp called for ' + @cTargetFileserver + ' / ' + @cFileName)

	create table #uftpoutput (widestring varchar(max))

	set @cSQLString = 'C:\"Program Files"\uftp_exe_W7_x64-5.0\uftp.exe -B 2250000 -b 1200 -R 160000 -s 50 -M ' + @cTargetFileserver + ' "' + @cFileName + '"'

	insert into #uftpoutput
	exec xp_cmdshell @cSQLString

	insert into synchronizerLog (logMessage)
	select widestring from #uftpoutput

	if exists (select top 1 widestring from #uftpoutput where widestring like '%error%' or widestring like '%failed%' or widestring like '%Transfer aborted%')
	begin
		set @bFailed =1
		while @nCounter <= 5 and @bFailed =1
		begin

			insert into synchronizerLog (logMessage)
			values('Retry attempt '+convert(varchar(2), @nCounter)+' to send BCP files')

			truncate table #uftpoutput

			insert into #uftpoutput
			exec xp_cmdshell @cSQLString

			insert into synchronizerLog (logMessage)
			select widestring from #uftpoutput

			if not exists (select top 1 widestring from #uftpoutput where widestring like '%error%' or widestring like '%failed%' or widestring like '%Transfer aborted%')
				set @bFailed =0

			set @nCounter = @nCounter +1

		end

		if @bFailed =1
		begin
			begin try
				declare @cErrorMessage varchar(8000)
				set @cErrorMessage = ''

				select @cErrorMessage = @cErrorMessage + widestring + '<br>' from #uftpoutput where isnull(widestring, '') <> ''
				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_sendFile_uftp', @cErrorMessage)
			end try
			begin catch
				insert into errorMessages (ukey_website, errorSource, errorMessage) values (-1, 'pr_sendFile_uftp', 'Unable to log an error')
			end catch
		end
	end

	drop table #uftpoutput

end
GO
