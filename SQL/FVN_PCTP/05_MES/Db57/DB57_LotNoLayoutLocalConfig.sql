/*
 DB57 local copy of published LOT layouts. Run on DB57, not on the MES database.
 DB57 never calls a function, procedure or query on MES and has no linked-server dependency.
 Flow: an operator/job runs MES.usp_FVN_LotNoLayout_ExportForDb57 on MES, serialises the two result sets to the
       XML documents below and runs dbo.usp_PCTP_LotNoLayoutLocal_Import on DB57.
 DB57 recomputes the checksum from the imported segments (same canonical text as MES.ufn_FVN_LotNoLayout_Checksum)
 and rejects the import on mismatch. Imported layouts are immutable; a changed definition under the same LayoutId
 is refused. A legacy procedure that meets a LayoutId it does not know must call dbo.usp_PCTP_LotNoLayoutLocal_Assert,
 which throws instead of guessing offsets.

 LayoutsXml : <Layouts><Layout LayoutId SiteCode LotType VersionNo LayoutMode LayoutStatus EffectiveFrom(yyyy-MM-dd) MaxLotLength Checksum/>...</Layouts>
 SegmentsXml: <Segments><Segment LayoutId SequenceNo SegmentCode SegmentLength ValueSource SourceParameter FormatCode IsRequired/>...</Segments>
 (empty SourceParameter/FormatCode attributes mean NULL). THROW range 55780-55789. SQL Server 2014 compatible.
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
GO
IF OBJECT_ID(N'dbo.PCTP_LotNoLayoutLocal',N'U') IS NULL
 CREATE TABLE dbo.PCTP_LotNoLayoutLocal
 (
  LayoutId bigint NOT NULL CONSTRAINT PK_PCTP_LotNoLayoutLocal PRIMARY KEY,
  SiteCode nvarchar(30) NOT NULL,
  LotType varchar(12) NOT NULL,
  VersionNo int NOT NULL,
  LayoutMode varchar(12) NOT NULL,
  LayoutStatus varchar(12) NOT NULL,
  EffectiveFrom date NOT NULL,
  MaxLotLength smallint NOT NULL,
  Checksum varchar(64) NOT NULL,
  ImportedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_PCTP_LotNoLayoutLocal_At DEFAULT(SYSUTCDATETIME())
 );
GO
IF OBJECT_ID(N'dbo.PCTP_LotNoLayoutSegmentLocal',N'U') IS NULL
 CREATE TABLE dbo.PCTP_LotNoLayoutSegmentLocal
 (
  LayoutId bigint NOT NULL,
  SequenceNo int NOT NULL,
  SegmentCode varchar(30) NOT NULL,
  SegmentLength smallint NOT NULL,
  ValueSource varchar(40) NOT NULL,
  SourceParameter nvarchar(100) NULL,
  FormatCode varchar(20) NULL,
  IsRequired bit NOT NULL,
  CONSTRAINT PK_PCTP_LotNoLayoutSegmentLocal PRIMARY KEY(LayoutId,SequenceNo),
  CONSTRAINT FK_PCTP_LotNoLayoutSegmentLocal_Layout FOREIGN KEY(LayoutId) REFERENCES dbo.PCTP_LotNoLayoutLocal(LayoutId)
 );
GO
IF OBJECT_ID(N'dbo.fn_PCTP_LotNoLayoutLocal_Checksum',N'FN') IS NOT NULL DROP FUNCTION dbo.fn_PCTP_LotNoLayoutLocal_Checksum;
GO
CREATE FUNCTION dbo.fn_PCTP_LotNoLayoutLocal_Checksum(@LayoutId bigint)
RETURNS varchar(64)
AS
BEGIN
 DECLARE @c nvarchar(3500);
 SELECT @c=l.SiteCode+N'|'+l.LotType+N'|'+CONVERT(nvarchar(12),l.VersionNo)+N'|'+l.LayoutMode+N'|'
          +CONVERT(nvarchar(10),l.EffectiveFrom,120)+N'|'+CONVERT(nvarchar(6),l.MaxLotLength)
 FROM dbo.PCTP_LotNoLayoutLocal l WHERE l.LayoutId=@LayoutId;
 IF @c IS NULL RETURN NULL;
 SET @c=@c+ISNULL((SELECT N'#'+CONVERT(nvarchar(12),s.SequenceNo)+N':'+s.SegmentCode+N':'+CONVERT(nvarchar(6),s.SegmentLength)
                        +N':'+s.ValueSource+N':'+ISNULL(s.SourceParameter,N'')+N':'+ISNULL(s.FormatCode,N'')+N':'+CONVERT(nvarchar(1),s.IsRequired)
                   FROM dbo.PCTP_LotNoLayoutSegmentLocal s WHERE s.LayoutId=@LayoutId ORDER BY s.SequenceNo
                   FOR XML PATH(N''),TYPE).value('.','nvarchar(3000)'),N'');
 RETURN CONVERT(varchar(64),HASHBYTES('SHA2_256',@c),2);
END;
GO
IF OBJECT_ID(N'dbo.usp_PCTP_LotNoLayoutLocal_Import',N'P') IS NOT NULL DROP PROCEDURE dbo.usp_PCTP_LotNoLayoutLocal_Import;
GO
CREATE PROCEDURE dbo.usp_PCTP_LotNoLayoutLocal_Import
 @LayoutsXml xml,@SegmentsXml xml
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @LayoutsXml IS NULL OR @SegmentsXml IS NULL OR @LayoutsXml.exist('/Layouts/Layout[1]')<>1
  THROW 55780,N'LayoutsXml must contain at least one Layout and SegmentsXml is required.',1;
 DECLARE @L TABLE(LayoutId bigint PRIMARY KEY,SiteCode nvarchar(30),LotType varchar(12),VersionNo int,LayoutMode varchar(12),
                  LayoutStatus varchar(12),EffectiveFrom date,MaxLotLength smallint,Checksum varchar(64));
 INSERT @L
 SELECT X.N.value('(@LayoutId)[1]','bigint'),X.N.value('(@SiteCode)[1]','nvarchar(30)'),X.N.value('(@LotType)[1]','varchar(12)'),
        X.N.value('(@VersionNo)[1]','int'),X.N.value('(@LayoutMode)[1]','varchar(12)'),X.N.value('(@LayoutStatus)[1]','varchar(12)'),
        X.N.value('(@EffectiveFrom)[1]','date'),X.N.value('(@MaxLotLength)[1]','smallint'),X.N.value('(@Checksum)[1]','varchar(64)')
 FROM @LayoutsXml.nodes('/Layouts/Layout') X(N);
 DECLARE @S TABLE(LayoutId bigint,SequenceNo int,SegmentCode varchar(30),SegmentLength smallint,ValueSource varchar(40),
                  SourceParameter nvarchar(100),FormatCode varchar(20),IsRequired bit,PRIMARY KEY(LayoutId,SequenceNo));
 INSERT @S
 SELECT X.N.value('(@LayoutId)[1]','bigint'),X.N.value('(@SequenceNo)[1]','int'),X.N.value('(@SegmentCode)[1]','varchar(30)'),
        X.N.value('(@SegmentLength)[1]','smallint'),X.N.value('(@ValueSource)[1]','varchar(40)'),
        NULLIF(X.N.value('string((@SourceParameter)[1])','nvarchar(100)'),N''),NULLIF(X.N.value('string((@FormatCode)[1])','varchar(20)'),''),
        X.N.value('(@IsRequired)[1]','bit')
 FROM @SegmentsXml.nodes('/Segments/Segment') X(N);
 IF EXISTS(SELECT 1 FROM @L WHERE LayoutStatus NOT IN('PUBLISHED','RETIRED') OR Checksum IS NULL)
  THROW 55781,N'Only PUBLISHED or RETIRED layouts with a checksum can be imported.',1;
 IF EXISTS(SELECT 1 FROM @S s WHERE NOT EXISTS(SELECT 1 FROM @L l WHERE l.LayoutId=s.LayoutId))
  THROW 55782,N'SegmentsXml references a layout that is not in LayoutsXml.',1;
 BEGIN TRY
  BEGIN TRANSACTION;
  /* A LayoutId already imported is immutable: only its status (PUBLISHED -> RETIRED) may change. */
  IF EXISTS(SELECT 1 FROM @L n JOIN dbo.PCTP_LotNoLayoutLocal o ON o.LayoutId=n.LayoutId WHERE o.Checksum<>n.Checksum)
   THROW 55783,N'An imported layout changed its definition under the same LayoutId. Refused.',1;
  UPDATE o SET LayoutStatus=n.LayoutStatus
  FROM dbo.PCTP_LotNoLayoutLocal o JOIN @L n ON n.LayoutId=o.LayoutId WHERE o.LayoutStatus<>n.LayoutStatus;
  INSERT dbo.PCTP_LotNoLayoutLocal(LayoutId,SiteCode,LotType,VersionNo,LayoutMode,LayoutStatus,EffectiveFrom,MaxLotLength,Checksum)
  SELECT n.LayoutId,n.SiteCode,n.LotType,n.VersionNo,n.LayoutMode,n.LayoutStatus,n.EffectiveFrom,n.MaxLotLength,n.Checksum
  FROM @L n WHERE NOT EXISTS(SELECT 1 FROM dbo.PCTP_LotNoLayoutLocal o WHERE o.LayoutId=n.LayoutId);
  INSERT dbo.PCTP_LotNoLayoutSegmentLocal(LayoutId,SequenceNo,SegmentCode,SegmentLength,ValueSource,SourceParameter,FormatCode,IsRequired)
  SELECT s.LayoutId,s.SequenceNo,s.SegmentCode,s.SegmentLength,s.ValueSource,s.SourceParameter,s.FormatCode,s.IsRequired
  FROM @S s WHERE NOT EXISTS(SELECT 1 FROM dbo.PCTP_LotNoLayoutSegmentLocal x WHERE x.LayoutId=s.LayoutId AND x.SequenceNo=s.SequenceNo);
  IF EXISTS(SELECT 1 FROM @L n WHERE dbo.fn_PCTP_LotNoLayoutLocal_Checksum(n.LayoutId)<>n.Checksum
                                  OR dbo.fn_PCTP_LotNoLayoutLocal_Checksum(n.LayoutId) IS NULL)
   THROW 55784,N'Checksum mismatch after import. The whole import was rolled back.',1;
  COMMIT TRANSACTION;
  SELECT LayoutId,SiteCode,LotType,VersionNo,LayoutStatus,EffectiveFrom,Checksum FROM dbo.PCTP_LotNoLayoutLocal
  WHERE LayoutId IN(SELECT LayoutId FROM @L) ORDER BY LayoutId;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF OBJECT_ID(N'dbo.usp_PCTP_LotNoLayoutLocal_Assert',N'P') IS NOT NULL DROP PROCEDURE dbo.usp_PCTP_LotNoLayoutLocal_Assert;
GO
CREATE PROCEDURE dbo.usp_PCTP_LotNoLayoutLocal_Assert
 @LayoutId bigint
AS
BEGIN
 SET NOCOUNT ON;
 IF @LayoutId IS NULL OR NOT EXISTS(SELECT 1 FROM dbo.PCTP_LotNoLayoutLocal WHERE LayoutId=@LayoutId)
  THROW 55785,N'LOT layout is not configured on DB57. Sync the published layout before processing this LOT; offsets are never guessed.',1;
 IF dbo.fn_PCTP_LotNoLayoutLocal_Checksum(@LayoutId)<>(SELECT Checksum FROM dbo.PCTP_LotNoLayoutLocal WHERE LayoutId=@LayoutId)
  THROW 55786,N'Local LOT layout checksum does not match its stored checksum. Re-sync before processing.',1;
END;
GO
