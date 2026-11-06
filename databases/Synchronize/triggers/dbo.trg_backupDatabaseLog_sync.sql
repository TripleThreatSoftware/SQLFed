-- ================================================================================================
-- Synchronize.dbo.trg_backupDatabaseLog_sync
--
-- Federation trigger for backupDatabaseLog, built from the standard template.
-- ================================================================================================
/****** Object:  Trigger [dbo].[trg_backupDatabaseLog_sync]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
create trigger [dbo].[trg_backupDatabaseLog_sync] on [dbo].[backupDatabaseLog] for insert, update, delete
as
begin
    declare @cDatabaseName varchar(100)
    set @cDatabaseName = DB_NAME()
    select * into #inserted from inserted
    select * into #deleted from deleted
    exec synchronize.dbo.pr_sync_trigger @cDatabaseName, 'backupDatabaseLog', 0
    drop table #inserted
    drop table #deleted
end
GO
