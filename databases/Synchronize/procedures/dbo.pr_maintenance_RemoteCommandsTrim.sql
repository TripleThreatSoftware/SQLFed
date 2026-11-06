-- ================================================================================================
-- Synchronize.dbo.pr_maintenance_RemoteCommandsTrim
--
-- Deletes REMOTECOMMANDS rows older than the TrimRemoteCommand setting (12 hours by default), in
-- batches of 2,500. Run hourly by the 'Synchronize - Trim RemoteCommands' job.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_maintenance_RemoteCommandsTrim]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE procedure [dbo].[pr_maintenance_RemoteCommandsTrim]
as
begin

	declare @nUkey bigint
	declare @nRowCount bigint
	declare @nInterval int
	declare @nTrimRemoteCommand int

	set @nInterval = 2500

	create table #remoteCommands (ukey int identity, ukey_command bigint)

	set @nTrimRemoteCommand =
		isnull(
			(select top 1 settingValue
				from dm_settings (nolock)
				where settingName = 'TrimRemoteCommand'
					and isnumeric(settingValue) = 1
				order by settingValue desc)
				, 12)

	insert into #remoteCommands (ukey_command)
	select ukey
		from remoteCommands (nolock)
		where ymd < dateAdd(day, -3, getDate())
			or (isAppliedLocally = 1 and ymd < dateAdd(hour, -@nTrimRemoteCommand, getDate()))

	set @nRowCount = (select max(ukey) from #remoteCommands)
	set @nUkey = 1

	while @nUkey <= @nRowCount
	begin

		delete a with (rowlock)
			from remoteCommands a
			join #remoteCommands b on a.ukey = b.ukey_command
			where b.ukey <= @nUkey + @nInterval

		waitfor delay '00:00:05'

		set @nUkey = @nUkey + @nInterval
	end

	drop table #remoteCommands

end
GO
