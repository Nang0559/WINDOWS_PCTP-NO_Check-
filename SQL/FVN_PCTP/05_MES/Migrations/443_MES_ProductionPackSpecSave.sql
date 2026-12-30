/* 443: lưu quy cách đóng gói THÀNH PHẨM (MES.FVN_ProductionPackSpec) + History. Cần 391. Test trên QA trước. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 64900,N'Sai database.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='391') THROW 64901,N'Cần migration 391.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='442' AND MigrationName=N'OperationComplete first step') THROW 64906,N'Cần migration 442 trước.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='443' AND MigrationName<>N'ProductionPackSpec save') THROW 64902,N'Số 443 đã được dùng.',1;
IF OBJECT_ID(N'MES.FVN_ProductionPackSpec_History',N'U') IS NULL
CREATE TABLE MES.FVN_ProductionPackSpec_History(
 Id bigint IDENTITY PRIMARY KEY, SiteCode nvarchar(30) NOT NULL, PartNo nvarchar(100) NOT NULL,
 CartonCu int NULL, CartonMoi int NOT NULL, PalletCu int NULL, PalletMoi int NULL,
 ThoiGian datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME(), NguoiThucHien nvarchar(100) NOT NULL);
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionPackSpec_GetForLot',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ProductionPackSpec_GetForLot;
GO
CREATE PROCEDURE MES.usp_FVN_ProductionPackSpec_GetForLot @ProductionLotId bigint AS
BEGIN
 SET NOCOUNT ON;
 SELECT o.SiteCode,o.ProductPartNo AS PartNo,s.QtyPerCarton,s.QtyPerPallet
 FROM MES.FVN_ProductionLot l
 JOIN MES.FVN_ProductionOrder o ON o.ProductionOrderId=l.ProductionOrderId
 LEFT JOIN MES.FVN_ProductionPackSpec s ON s.SiteCode=o.SiteCode AND s.PartNo=o.ProductPartNo AND s.IsActive=1
 WHERE l.ProductionLotId=@ProductionLotId;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionPackSpec_Save',N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ProductionPackSpec_Save;
GO
CREATE PROCEDURE MES.usp_FVN_ProductionPackSpec_Save
 @SiteCode nvarchar(30),@PartNo nvarchar(100),@QtyPerCarton int,@QtyPerPallet int=NULL,@ActorCode nvarchar(100) AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @QtyPerCarton IS NULL OR @QtyPerCarton NOT BETWEEN 1 AND 9999 OR (@QtyPerPallet IS NOT NULL AND @QtyPerPallet NOT BETWEEN 1 AND 9999)
  THROW 64903,N'SL/thùng bắt buộc 1..9999; SL/palet để trống hoặc 1..9999.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 64904,N'Thiếu người thực hiện.',1;
 IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo) THROW 64905,N'Part không có ở Site này.',1;
 BEGIN TRANSACTION;
  DECLARE @c int,@p int;
  SELECT @c=QtyPerCarton,@p=QtyPerPallet FROM MES.FVN_ProductionPackSpec WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
  IF @@ROWCOUNT=0
   INSERT MES.FVN_ProductionPackSpec(SiteCode,PartNo,QtyPerCarton,QtyPerPallet,IsActive,UpdatedBy)
   VALUES(@SiteCode,@PartNo,@QtyPerCarton,@QtyPerPallet,1,@ActorCode);
  ELSE
   UPDATE MES.FVN_ProductionPackSpec SET QtyPerCarton=@QtyPerCarton,QtyPerPallet=@QtyPerPallet,IsActive=1,
    UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode WHERE SiteCode=@SiteCode AND PartNo=@PartNo;
  INSERT MES.FVN_ProductionPackSpec_History(SiteCode,PartNo,CartonCu,CartonMoi,PalletCu,PalletMoi,NguoiThucHien)
  VALUES(@SiteCode,@PartNo,@c,@QtyPerCarton,@p,@QtyPerPallet,@ActorCode);
 COMMIT;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_ProductionPackSpec_Save',N'P') IS NOT NULL
 AND NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='443')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('443',N'ProductionPackSpec save');
GO
