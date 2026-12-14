/*
 Migration 311: tra cứu và in lại tem THÙNG THÀNH PHẨM NHIỀU LOT (thùng sinh ra từ ghép LOT thủ công, migration 308).
  Lỗi cần vá: MES.usp_FVN_FgHU_Get và MES.usp_FVN_FgHU_LabelData đọc MES.vw_FVN_FgCartonBalance, mà view này trả MỘT DÒNG MỖI LOT.
   - FgHU_Get: thùng nhiều LOT trả nhiều dòng; FgCartonService.GetCarton lấy dòng đầu nên màn hình thấy SL của một LOT (sai SL, sai IsPartial).
   - FgHU_LabelData: trả nhiều dòng cho một QR nên đếm tem không khớp và in sai khi in lại.
  Sửa: cả hai trả đúng MỘT DÒNG cho mỗi thùng. Thùng một LOT: giá trị giữ nguyên như 290. Thùng nhiều LOT: SL cộng các LOT; chuỗi "LOT-SL,LOT-SL"
  theo FIFO (cùng định dạng tem ghép cũ, đọc được bởi MergeLotChainRules / TachLotPrintService.BuildMergeLabelReport). FgHU_Get có thêm cột LotCount, LotChain.
  Không đổi view, không đổi dữ liệu. Chưa đánh dấu MULTILOT_READY (cần thử trên bản sao DB rồi dùng usp_FVN_HandlingUnit_MultiLotReaderSet kèm Evidence).
 Cần 308. THROW 61100-61109. SQL Server 2016 RTM (không CREATE OR ALTER). Chưa chạy thử trên SQL Server. Rollback: Rollback/311_ROLLBACK.sql.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME()<>N'FVN_PCTP' THROW 61101,N'Migration 311 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='308') THROW 61102,N'Cần migration 308.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='311') THROW 61103,N'Migration 311 đã được ghi nhận.',1;
IF OBJECT_ID(N'MES.vw_FVN_FgCartonBalance',N'V') IS NULL OR OBJECT_ID(N'MES.ufn_FVN_FgLotFifoKey') IS NULL
    THROW 61104,N'Thiếu vw_FVN_FgCartonBalance hoặc ufn_FVN_FgLotFifoKey.',1;
GO
ALTER PROCEDURE MES.usp_FVN_FgHU_Get @SiteCode nvarchar(30),@QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    /* Một dòng cho mỗi thùng. Thùng một LOT: giống hệt 290. Thùng nhiều LOT: cộng SL các LOT, InternalLotNo / ProductionLotCode = chuỗi "LOT-SL,...". */
    SELECT b.HandlingUnitId,b.QrPayload,b.ContainerCode,MAX(b.PartNo) AS PartNo,
           CASE WHEN COUNT(*)=1 THEN MAX(b.InternalLotNo) ELSE ch.LotChain END AS InternalLotNo,
           CASE WHEN COUNT(*)=1 THEN MAX(b.ProductionLotCode) ELSE ch.LotChain END AS ProductionLotCode,
           SUM(b.PackedQty) AS PackedQty,SUM(b.EffectiveQty) AS EffectiveQty,MAX(b.MinCloseQty) AS MinCloseQty,
           CASE WHEN MAX(b.MinCloseQty)>0 AND SUM(b.EffectiveQty)<MAX(b.MinCloseQty) THEN 1 ELSE 0 END AS IsPartial,
           MIN(b.IsFree) AS IsFree,MAX(b.HandlingUnitStatus) AS HandlingUnitStatus,
           COUNT(*) AS LotCount,ch.LotChain AS LotChain
    FROM MES.vw_FVN_FgCartonBalance b
    OUTER APPLY (SELECT LEFT(STUFF((SELECT N','+ml.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,c.PackedQty))
                                    FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                                    WHERE c.HandlingUnitId=b.HandlingUnitId ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo
                                    FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N''),600) AS LotChain) ch
    WHERE b.SiteCode=UPPER(LTRIM(RTRIM(@SiteCode))) AND b.QrPayload=LTRIM(RTRIM(@QrPayload))
    GROUP BY b.HandlingUnitId,b.QrPayload,b.ContainerCode,ch.LotChain;
END;
GO
ALTER PROCEDURE MES.usp_FVN_FgHU_LabelData @SiteCode nvarchar(30),@QrList nvarchar(max)
AS
BEGIN
    SET NOCOUNT ON;
    SET @SiteCode=UPPER(LTRIM(RTRIM(@SiteCode)));
    DECLARE @Xml xml=CONVERT(xml,N'<r><i>'+REPLACE(ISNULL(@QrList,N''),N';',N'</i><i>')+N'</i></r>');
    CREATE TABLE #Out(Seq int NOT NULL,Model nvarchar(48) NULL,ShiftCode nvarchar(10) NULL,Quantity9 numeric(18,0) NOT NULL,DocDate nvarchar(16) NULL,
        ItemCode nvarchar(100) NOT NULL,ItemName nvarchar(200) NULL,ItemLotCode nvarchar(600) NOT NULL,EmployeeCode nvarchar(24) NOT NULL,
        Group1 nvarchar(10) NOT NULL,DeptName nvarchar(50) NOT NULL,QRCODE nvarchar(256) NULL);
    /* Một dòng cho mỗi HU: thùng một LOT giữ nguyên hành vi cũ; thùng nhiều LOT (ghép khác LOT) in chuỗi "LOT-SL,LOT-SL" theo FIFO như tem ghép cũ. */
    CREATE TABLE #B(QrPayload nvarchar(120) NOT NULL,PartNo nvarchar(100) NOT NULL,InternalLotNo nvarchar(120) NULL,EffectiveQty decimal(19,6) NOT NULL,
                    LotCount int NOT NULL,LotChain nvarchar(600) NULL);
    INSERT #B(QrPayload,PartNo,InternalLotNo,EffectiveQty,LotCount,LotChain)
    SELECT b.QrPayload,MAX(b.PartNo),
           CASE WHEN COUNT(*)=1 THEN MAX(b.InternalLotNo)
                ELSE (SELECT TOP (1) c.InternalLotNo FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                      WHERE c.HandlingUnitId=b.HandlingUnitId ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo) END,
           SUM(b.EffectiveQty),COUNT(*),
           CASE WHEN COUNT(*)=1 THEN NULL
                ELSE LEFT(STUFF((SELECT N','+ml.LotNo+N'-'+CONVERT(nvarchar(20),CONVERT(bigint,c.PackedQty))
                                 FROM MES.FVN_HandlingUnitContent c JOIN MES.FVN_MaterialLot ml ON ml.MaterialLotId=c.MaterialLotId
                                 WHERE c.HandlingUnitId=b.HandlingUnitId ORDER BY MES.ufn_FVN_FgLotFifoKey(ml.LotNo),ml.LotNo
                                 FOR XML PATH(N''),TYPE).value('.','nvarchar(max)'),1,1,N''),600) END
    FROM MES.vw_FVN_FgCartonBalance b
    WHERE b.SiteCode=@SiteCode
      AND b.QrPayload IN(SELECT LTRIM(RTRIM(T.C.value('.','nvarchar(120)'))) FROM @Xml.nodes('/r/i') T(C))
    GROUP BY b.HandlingUnitId,b.QrPayload;
    IF EXISTS(SELECT 1 FROM #B WHERE LotCount>1 AND EffectiveQty<>ROUND(EffectiveQty,0))
        THROW 61100,N'SL thùng nhiều LOT phải là số nguyên mới in được tem ghép.',1;
    INSERT #Out(Seq,Model,ShiftCode,Quantity9,DocDate,ItemCode,ItemLotCode,EmployeeCode,Group1,DeptName,QRCODE)
    SELECT t.Seq,pp.ModelCode,SUBSTRING(b.InternalLotNo,12,1),CONVERT(numeric(18,0),b.EffectiveQty),
           RIGHT(LEFT(b.InternalLotNo,6),2)+N'/'+SUBSTRING(b.InternalLotNo,3,2)+N'/'+LEFT(b.InternalLotNo,2),
           b.PartNo,CASE WHEN b.LotCount>1 THEN b.LotChain ELSE b.InternalLotNo+RIGHT(N'0000'+CONVERT(nvarchar(20),CONVERT(bigint,b.EffectiveQty)),4) END,N'',N'',N'',b.QrPayload
    FROM (SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1','int') AS Seq,LTRIM(RTRIM(T.C.value('.','nvarchar(120)'))) AS Qr
          FROM @Xml.nodes('/r/i') T(C)) t
    JOIN #B b ON b.QrPayload=t.Qr
    LEFT JOIN dbo.FVN_PartOperationalProfile pp ON pp.SiteCode=@SiteCode AND pp.PartNo=b.PartNo AND pp.IsActive=1
    WHERE t.Qr<>N'';
    IF (SELECT COUNT(*) FROM #Out)<>(SELECT COUNT(*) FROM @Xml.nodes('/r/i') T(C) WHERE LTRIM(RTRIM(T.C.value('.','nvarchar(120)')))<>N'')
        THROW 61946,N'Có QR thùng không thuộc Site này hoặc không phải thùng thành phẩm.',1;
    DECLARE @DescCol sysname=NULL;
    IF OBJECT_ID(N'IFS.FVN_InventoryPart',N'U') IS NOT NULL
        SELECT TOP (1) @DescCol=c.name FROM sys.columns c WHERE c.object_id=OBJECT_ID(N'IFS.FVN_InventoryPart') AND c.name IN(N'Description',N'PartDescription',N'PartName')
        ORDER BY CASE c.name WHEN N'Description' THEN 0 WHEN N'PartDescription' THEN 1 ELSE 2 END;
    IF @DescCol IS NOT NULL
    BEGIN
        DECLARE @NameSql nvarchar(max)=N'UPDATE o SET ItemName=LEFT(ip.'+QUOTENAME(@DescCol)+N',200) FROM #Out o JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=@SiteCode AND ip.PartNo=o.ItemCode;';
        EXEC sys.sp_executesql @NameSql,N'@SiteCode nvarchar(30)',@SiteCode=@SiteCode;
    END;
    UPDATE #Out SET ItemName=ISNULL(NULLIF(LTRIM(RTRIM(ItemName)),N''),ItemCode);
    SELECT Model,ShiftCode,Quantity9,DocDate,ItemCode,ItemName,ItemLotCode,EmployeeCode,Group1,DeptName,QRCODE FROM #Out ORDER BY Seq;
END;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='311')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
    VALUES('311',N'FG HU lookup and label data return one row per carton (multi-LOT chain)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='311';
GO
