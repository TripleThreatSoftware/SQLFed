-- ================================================================================================
-- Synchronize.dbo.pr_returnCommands
--
-- Called by each node on every loop to fetch the FedMaster COMMANDS rows it hasn't downloaded yet.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_returnCommands]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
-- select top 10 * from synchronize.dbo.commands
create procedure [dbo].[pr_returnCommands] (@nGreaterThan bigint, @nLessThanOrEqualTo bigint)
as
begin

	select ukey, ymd, databaseName, tableName, commandString, @@servername as servername
		from commands (nolock)
		where ukey > @nGreaterThan
			and ukey <= @nLessThanOrEqualTo
end
GO
