-- ================================================================================================
-- Synchronize.dbo.dm_settings
--
-- SQLFed's settings as name/value pairs. Command Threshold: number of local commands that makes the
-- Synchronize job stop itself, on the assumption they are a mistake (default 10,000). Federation:
-- this node's role, Master or Slave. FederationMasterServerName: the server holding the FedMaster
-- role. FederationUse: whether to talk to the Primary or Secondary FedMaster (every node must use
-- the same one). Is Slow Pipe: this node is far from FedMaster and may receive large batches as
-- bulk files. Max Upload Minutes: age of un-uploaded commands that makes the job stop itself, so
-- stale changes can't overwrite newer ones (default 90). Security Zone: the zone this node operates
-- in, such as US or EU. Verbose Logging: write detailed logging to synchronizerLog. TrimCommand /
-- TrimRemoteCommand: hours of COMMANDS and REMOTECOMMANDS to keep (default 12). AlertFrom /
-- AlertTo: addresses for SQLFed alerts.
-- ================================================================================================
/****** Object:  Table [dbo].[dm_settings]    Script Date: 11/6/2026 12:01:25 PM ******/
SET ANSI_NULLS ON
GO
SET QUOTED_IDENTIFIER ON
GO
CREATE TABLE [dbo].[dm_settings](
	[ukey] [int] IDENTITY(1,1) NOT NULL,
	[settingName] [varchar](100) NULL,
	[settingValue] [varchar](500) NULL
) ON [PRIMARY]
GO
