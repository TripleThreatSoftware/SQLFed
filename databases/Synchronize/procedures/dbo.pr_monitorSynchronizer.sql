-- ================================================================================================
-- Synchronize.dbo.pr_monitorSynchronizer
--
-- Checks every node returned by fn_returnSynchronizedNodes: alerts if a node can't be reached, or
-- if its REMOTECOMMANDS has nothing downloaded in the last 15 minutes.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_monitorSynchronizer]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE procedure [dbo].[pr_monitorSynchronizer]
as
begin

	declare @nRowCount int
	declare @cAlertFrom varchar(500)
	set @cAlertFrom = (select top 1 settingValue from dm_settings where settingName = 'AlertFrom')
	declare @cAlertTo varchar(500)
	set @cAlertTo = (select top 1 settingValue from dm_settings where settingName = 'AlertTo')
	declare @cSubject varchar(500)
	declare @cNodeName varchar(200)
	declare @cSQLString nvarchar(4000)
	declare @cBody varchar(8000)
	declare @nUkey int
	declare @cSQLCommand nvarchar(4000)
	declare @dStartDate datetime
	declare @dEndDate datetime

	--*****************************************************************************************************************************************
	--*****************************************************************************************************************************************

	declare @alive table (ukey int, websiteURL varchar(200), nodeName varchar(200))
	declare @nodes table (ukey int identity, nodeName varchar(200))

	insert into @nodes (nodeName)
	select nodename from fn_returnSynchronizedNodes('all')

	delete from @nodes where nodeName = @@servername

	--*****************************************************************************************************************************************
	--*****************************************************************************************************************************************
	-- we set these here so they are uniform for each query
	set @dStartDate = dateadd(day, datediff(day, 0, dateAdd(day, -3, getDate())), 0)
	set @dEndDate = dateAdd(hour, -1, getDate())

	--*****************************************************************************************************************************************
	--*****************************************************************************************************************************************
	-- Check that each server is online

	set @cNodeName = ''

	while exists (select top 1 nodeName from @nodes where nodeName > @cNodeName and nodeName <> @@servername)
	begin
		select top 1
			@cNodeName = nodeName
			from @nodes
			where nodeName > @cNodeName
				and nodeName <> @@servername
			order by nodeName

		set @cSQLString = 'select * from openquery([' + @cNodeName + '], ''select @@servername'')'

		begin try
			exec sp_executesql @cSQLString
		end try
		begin catch
			waitfor delay '00:00:30.000'

			begin try
				exec sp_executesql @cSQLString
			end try
			begin catch
				set @cBody = 'Synchronized server ' + isnull(@cNodeName, 'N/A') + ' is not available at ' + convert(varchar(20), getDate(), 120) + '. <br>' + error_message()
				set @cSubject = 'Synchronized server ' + isnull(@cNodeName, 'N/A') + ' is not available at ' + convert(varchar(20), getDate(), 120) + '.'

				exec pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cBody

				--print @cBody
				--print @cSubject

				delete from @nodes where nodeName = @cNodeName

			end catch
		end catch
	end

	--*****************************************************************************************************************************************
	--*****************************************************************************************************************************************
	-- Check that each server is online and synchronizer is current

	declare @dLatestRemoteCommands dateTime
	create table #maxYMD (maxYMD dateTime)

	set @cNodeName = ''

	while exists (select top 1 nodeName from @nodes where nodeName > @cNodeName and nodeName <> @@servername)
	begin
		select top 1
			@cNodeName = nodeName
			from @nodes
			where nodeName > @cNodeName
				and nodeName <> @@servername
			order by nodeName

		truncate table #maxYMD

		set @cSQLString = 'select maxYMD from openquery([' + @cNodeName + '], ''select max(ymd) as maxYMD from synchronize..remoteCommands (nolock)'')'

		begin try
			insert into #maxYMD (maxYMD)
			exec sp_executesql @cSQLString
		end try
		begin catch
			waitfor delay '00:00:30.000'

			begin try
				insert into #maxYMD (maxYMD)
				exec sp_executesql @cSQLString
			end try
			begin catch
				set @cBody = 'Synchronized server ' + isnull(@cNodeName, 'N/A') + ' is not available at ' + convert(varchar(20), getDate(), 120) + '. <br>' + error_message()
				set @cSubject = 'Synchronized server ' + isnull(@cNodeName, 'N/A') + ' is not available at ' + convert(varchar(20), getDate(), 120) + '.'

				exec pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cBody

				delete from @nodes where nodeName = @cNodeName
			end catch
		end catch

		set @dLatestRemoteCommands = null
		set @dLatestRemoteCommands = (select top 1 maxYMD from #maxYMD)

		if @dLatestRemoteCommands is null or @dLatestRemoteCommands < dateadd(minute, -15, getDate())
		begin
			set @cBody = 'Synchronized server ' + isnull(@cNodeName, 'N/A') + ' not synchronizing. Last REMOTECOMMANDS at ' + isnull(convert(varchar(20), @dLatestRemoteCommands, 120), 'N/A') + '.'
			set @cSubject = 'Synchronized server ' + isnull(@cNodeName, 'N/A') + ' not synchronizing. Last REMOTECOMMANDS at ' + isnull(convert(varchar(20), @dLatestRemoteCommands, 120), 'N/A') + '.'

			print @cSubject
			print @cBody
			exec pr_sendEmail @cAlertFrom, @cAlertTo, @cSubject, @cBody
		end
	end

	drop table #maxYMD

end
GO
