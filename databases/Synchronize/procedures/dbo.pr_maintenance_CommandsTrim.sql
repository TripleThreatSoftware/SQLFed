-- ================================================================================================
-- Synchronize.dbo.pr_maintenance_CommandsTrim
--
-- Deletes COMMANDS rows older than the TrimCommand setting (12 hours by default), in batches of
-- 2,500. Run hourly by the 'Synchronize - Trim Commands' job.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_maintenance_CommandsTrim]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
create procedure [dbo].[pr_maintenance_CommandsTrim]
as
begin

	declare @nUkey bigint
	declare @nRowCount bigint
	declare @nInterval int
	declare @nTrimCommand int

	set @nInterval = 2500

	create table #Commands (ukey int identity, ukey_command bigint)

	set @nTrimCommand =
		isnull(
			(select top 1 settingValue
				from dm_settings (nolock)
				where settingName = 'TrimCommand'
					and isnumeric(settingValue) = 1
				order by settingValue desc)
				, 12)

	insert into #Commands (ukey_command)
	select ukey
		from Commands (nolock)
		where ymd < dateAdd(hour, -@nTrimCommand, getDate())

	set @nRowCount = (select max(ukey) from #Commands)
	set @nUkey = 1

	while @nUkey <= @nRowCount
	begin

		delete a with (rowlock)
			from Commands a
			join #Commands b on a.ukey = b.ukey_command
			where b.ukey <= @nUkey + @nInterval

		waitfor delay '00:00:05'

		set @nUkey = @nUkey + @nInterval
	end

	drop table #Commands

end
GO
