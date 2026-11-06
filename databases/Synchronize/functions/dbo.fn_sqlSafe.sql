-- ================================================================================================
-- Synchronize.dbo.fn_sqlSafe
--
-- Removes single quotes from a string before it is used in dynamic SQL.
-- ================================================================================================
/****** Object:  UserDefinedFunction [dbo].[fn_sqlSafe]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE function [dbo].[fn_sqlSafe](@cString varchar(max))
returns varchar(max)
as
begin

	return replace(@cString, '''', '')

end
GO
