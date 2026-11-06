-- ================================================================================================
-- Synchronize.dbo.pr_sendEmail
--
-- Sends SQLFed's alerts. Ships as a stub: edit it to use Database Mail, or your own mail procedure.
-- ================================================================================================
/****** Object:  StoredProcedure [dbo].[pr_sendEmail]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
create procedure [dbo].[pr_sendEmail] (@cFrom varchar(500), @cTo varchar(500), @cSubject varchar(500), @cBody varchar(8000))
as
begin
	print 'I am a stub'

end
GO
