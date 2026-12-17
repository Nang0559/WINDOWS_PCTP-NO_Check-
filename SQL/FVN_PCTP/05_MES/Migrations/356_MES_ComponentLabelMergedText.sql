/* 356 - usp_FVN_ComponentHU_LabelData trả thêm MergedLotCode và LotListText (tem ghép linh kiện: "TEM GHÉP" + "LOT: SL" trên nhãn).
   Giữ nguyên mọi cột và thứ tự cũ (233 + vá 352: TemNo đọc cả FVN|LOT|STT); chỉ THÊM 2 cột cuối. Không đổi dữ liệu, không đổi QR.
   Cần 352 và 355 (MES.ufn_FVN_HandlingUnitLabelMerge). SQL Server 2016 RTM. Rollback: Rollback/356_ROLLBACK.sql (trả về bản 352 qua backup). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 65620,N'Migration 356 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='352') OR NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='355')
    THROW 65621,N'Cần migration 352 và 355 trước 356.',1;
IF OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData',N'P') IS NULL OR OBJECT_ID(N'MES.ufn_FVN_HandlingUnitLabelMerge') IS NULL
    THROW 65622,N'Thiếu usp_FVN_ComponentHU_LabelData hoặc ufn_FVN_HandlingUnitLabelMerge.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='356') THROW 65623,N'356 đã được ghi nhận.',1;
GO
IF OBJECT_ID(N'MES.FVN_Proc356Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Proc356Backup(ModuleName sysname NOT NULL PRIMARY KEY, DefinitionBefore nvarchar(max) NOT NULL, BackedUpAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_Proc356Backup WHERE ModuleName=N'MES.usp_FVN_ComponentHU_LabelData')
    INSERT MES.FVN_Proc356Backup(ModuleName,DefinitionBefore) SELECT N'MES.usp_FVN_ComponentHU_LabelData',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData',N'P'));
GO
ALTER PROCEDURE MES.usp_FVN_ComponentHU_LabelData
    @SiteCode nvarchar(30), @QrList nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    /* 352 */ /* 356 */
    SET @SiteCode = UPPER(LTRIM(RTRIM(ISNULL(@SiteCode, N''))));
    SET @QrList = NULLIF(LTRIM(RTRIM(@QrList)), N'');
    IF @SiteCode = N'' OR @QrList IS NULL THROW 61470, 'Site and QR list are required.', 1;

    DECLARE @Xml xml = CONVERT(xml, N'<r><i>' + REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@QrList,
        N'&', N'&amp;'), N'<', N'&lt;'), N'>', N'&gt;'), N'"', N'&quot;'), N';', N'</i><i>') + N'</i></r>');
    DECLARE @Qr TABLE(Pos int NOT NULL PRIMARY KEY, QrPayload nvarchar(400) NOT NULL);
    INSERT @Qr(Pos, QrPayload)
    SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1', 'int'), LTRIM(RTRIM(T.C.value('.', 'nvarchar(400)')))
    FROM @Xml.nodes('/r/i') T(C);
    DELETE @Qr WHERE QrPayload = N'';

    SELECT h.HandlingUnitId AS ComponentLotId,
           ISNULL(origin.LotIssueDate, CONVERT(date, h.CreatedAtUtc)) AS LotIssueDate,
           CONVERT(int, ROW_NUMBER() OVER (ORDER BY q.Pos)) AS Seq,
           b.PartNo, origin.PartDescription, origin.[LineNo], origin.SupplierCode, origin.SupplierName,
           h.QrPayload, b.LotNo,
           CASE WHEN (h.QrPayload LIKE N'FVN1|%|%' OR h.QrPayload LIKE N'FVN|%|%')
                THEN TRY_CONVERT(int, RIGHT(h.QrPayload, CHARINDEX(N'|', REVERSE(h.QrPayload)) - 1)) ELSE 0 END AS TemNo,
           CASE WHEN b.PartNotIssuedQty > 0 THEN b.PartNotIssuedQty ELSE b.EffectivePackedQty END AS IssuedQty,
           h.HandlingUnitStatus, b.PartNotIssuedQty, b.EffectivePackedQty, b.CartonMaterialState, h.ContainerCode,
           mg.MergedLotCode, mg.LotListText
    FROM @Qr q
    JOIN MES.FVN_HandlingUnit h ON h.SiteCode = @SiteCode AND h.QrPayload = q.QrPayload
    JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId = h.HandlingUnitId
    OUTER APPLY MES.ufn_FVN_HandlingUnitLabelMerge(h.HandlingUnitId) mg
    OUTER APPLY
    (
        SELECT TOP (1) cl.LotIssueDate, pl.PartDescription, pl.[LineNo], po.SupplierCode, po.SupplierNameSnapshot AS SupplierName
        FROM MES.FVN_ComponentLot cl
        JOIN MES.FVN_ComponentPurchaseOrderLine pl ON pl.PurchaseOrderLineId = cl.PurchaseOrderLineId
        JOIN MES.FVN_ComponentPurchaseOrder po ON po.PurchaseOrderId = pl.PurchaseOrderId
        WHERE cl.SiteCode = h.SiteCode AND cl.PartNo = b.PartNo AND cl.MaterialLotId = b.MaterialLotId
        ORDER BY CASE WHEN cl.QrPayload = h.QrPayload THEN 0 ELSE 1 END, cl.ComponentLotId
    ) origin
    ORDER BY q.Pos;
END;
GO
IF CHARINDEX(N'/* 356 */',ISNULL(OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentHU_LabelData',N'P')),N''))=0
    THROW 65624,N'356 chưa vá được usp_FVN_ComponentHU_LabelData; KHÔNG ghi sổ migration.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='356')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('356',N'Component HU label data: MergedLotCode + LotListText');
GO
