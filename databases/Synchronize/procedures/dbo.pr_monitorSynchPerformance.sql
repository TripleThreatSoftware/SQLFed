-- ================================================================================================
-- Synchronize.dbo.pr_monitorSynchPerformance
--
-- Checks every node in the federation and alerts on any node whose apply time is over 90 seconds,
-- or whose most recently applied remote command is more than 5 minutes old.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_monitorSynchPerformance]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
--select * from openquery(web04, 'select count(*), min(ymd) from synchronize..commands (nolock)')
--select count(*), min(ymd) from synchronize..commands (nolock)
--select * from openquery(web09, 'select count(*), min(ymd) from synchronize..commands (nolock)')
--select * from openquery(web14, 'select count(*), min(ymd) from synchronize..commands (nolock)')

CREATE procedure [dbo].[pr_monitorSynchPerformance]
as
begin

	declare @nUkey int
	declare @cNodeName varchar(200)
	declare @cSQLCommand nvarchar(4000)

	declare @nodes table (ukey int identity, nodeName varchar(200))
	declare @nodePerformance table (servername varchar(100), queueLength int, oldestTransaction dateTime, applySeconds int, currentTime dateTime, currentTime_local dateTime, maxAppliedDate datetime)

	insert into @nodes (nodeName)
	select nodename from fn_returnSynchronizedNodes('all')

	delete from @nodes where nodeName = @@servername

	set @nUkey = 0

	-- loop through to get stats from remote servers
	while exists (select top 1 ukey from @nodes where ukey > @nUkey and nodeName <> @@servername)
	begin
		select top 1
			@nUkey = ukey,
			@cNodeName = nodeName
			from @nodes
			where ukey > @nUkey
				and nodeName <> @@servername
			order by ukey

		set @cSQLCommand = 'select ''' + @cNodeName + ''' as [nodeName], *, getDate() from openquery([' + @cNodeName + '], ''select count(*), min(ymd), avg(datediff(second, ymd, appliedDate)) as applyTime, getDate() as currentTime, max(appliedDate) as maxAppliedDate from synchronize.dbo.remoteCommands (nolock) where ymd >= dateAdd(minute, -15, getDate())'')'

		--print @cSQLCommand

		insert into @nodePerformance
		exec sp_executeSQL @cSQLCommand

	end

	-- get stats from local fedmaster server
	insert into @nodePerformance
	select @@servername, count(*), min(ymd), avg(datediff(second, ymd, appliedDate)) as applyTime, getDate() as currentTime, getdate(), max(appliedDate) as maxAppliedDate from remoteCommands (nolock) where ymd >= dateAdd(minute, -15, getDate())

	update @nodePerformance
		set applySeconds = applySeconds - abs(dateDiff(second, currentTime, currentTime_local))

-- select * from @nodePerformance

	-- select top 100 * from errorMessages where errorSource like '%synch%' order by ymd desc
	insert into errorMessages (ukey_website, errorSource, errorMessage)
	select 0, 'Synchronizer' + isnull('-' + serverName, ''), 'Server ' + isnull(serverName, 'N/A') + ' taking ' + convert(varchar(20), applySeconds) + 's to apply ' + AppDb_master.dbo.fn_returnFormattedInt(queueLength) + ' commands over the last 15 minutes.'
		from @nodePerformance
		where applySeconds >= 90

	insert into errorMessages (ukey_website, errorSource, errorMessage)
	select 0, 'Synchronizer' + isnull('-' + serverName, ''), 'Server ' + isnull(serverName, 'N/A') +' last applied remote command is older than 5 minutes. Lastest applied time (' + isnull(convert(varchar(20), maxAppliedDate), 'is too long ago') + ').'
		from @nodePerformance
		where (datediff(minute, maxAppliedDate, getdate()) > 5
				or maxAppliedDate is null)

end
GO
