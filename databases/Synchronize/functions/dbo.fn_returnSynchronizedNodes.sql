-- ================================================================================================
-- Synchronize.dbo.fn_returnSynchronizedNodes
--
-- Returns the list of federated nodes that pr_monitorSynchronizer checks. Ships as a stub that
-- returns no nodes: edit it to return your node names.
-- ================================================================================================
/****** Object:  UserDefinedFunction [dbo].[fn_returnSynchronizedNodes]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER OFF
GO
CREATE function [dbo].[fn_returnSynchronizedNodes](@cDataCenters varchar(500) = 'All')
RETURNS @nodes TABLE (
	ukey int identity,
	nodeName varchar(200)
	)
as
begin

	-- i am a stub

	return
end
GO
