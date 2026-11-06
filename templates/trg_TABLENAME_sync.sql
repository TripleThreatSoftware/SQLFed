-- ================================================================================================
-- Federation trigger template
--
-- Add this trigger to every table you federate, replacing TABLENAME. The last argument to
-- pr_sync_trigger is 1 when the table has an IDENTITY column whose values must match across nodes
-- (the generated INSERT uses IDENTITY_INSERT), otherwise 0. The table also needs a syncGUID
-- uniqueidentifier column with a default of NEWID(). install/Add-FederatedTable.ps1 does all of
-- this for you.
-- ================================================================================================

create trigger [dbo].[trg_TABLENAME_sync] on [dbo].[TABLENAME] for insert, update, delete
as
begin
	declare @cDatabaseName varchar(100)
	set @cDatabaseName = DB_NAME()

	select * into #inserted from inserted
	select * into #deleted from deleted

	exec synchronize.dbo.pr_sync_trigger @cDatabaseName, 'TABLENAME', 1

	drop table #inserted
	drop table #deleted
end
