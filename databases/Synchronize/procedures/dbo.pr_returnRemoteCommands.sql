-- ================================================================================================
-- Synchronize.dbo.pr_returnRemoteCommands
--
-- Called by each node on every loop to fetch the REMOTECOMMANDS rows it hasn't downloaded yet.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_returnRemoteCommands]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
create procedure [dbo].[pr_returnRemoteCommands] (@nGreaterThan bigint, @nLessThanOrEqualTo bigint)
as
begin

	select ymd, servername, ukey_local, databaseName, tableName, commandString
		from remoteCommands (nolock)
		where ukey > @nGreaterThan
			and ukey <= @nLessThanOrEqualTo

end
GO
