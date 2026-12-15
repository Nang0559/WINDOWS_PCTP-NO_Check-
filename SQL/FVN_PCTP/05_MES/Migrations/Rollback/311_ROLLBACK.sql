/* Rollback 311: khôi phục usp_FVN_FgHU_Get / usp_FVN_FgHU_LabelData của migration 290 (một dòng mỗi LOT). */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
ALTER PROCEDURE MES.usp_FVN_FgHU_Get @SiteCode nvarchar(30),@QrPayload nvarchar(120)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT b.HandlingUnitId,b.QrPayload,b.ContainerCode,b.PartNo,b.InternalLotNo,b.ProductionLotCode,b.PackedQty,b.EffectiveQty,
           b.MinCloseQty,b.IsPartial,b.IsFree,b.HandlingUnitStatus
    FROM MES.vw_FVN_FgCartonBalance b WHERE b.SiteCode=UPPER(LTRIM(RTRIM(@SiteCode))) AND b.QrPayload=LTRIM(RTRIM(@QrPayload));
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
    INSERT #Out(Seq,Model,ShiftCode,Quantity9,DocDate,ItemCode,ItemLotCode,EmployeeCode,Group1,DeptName,QRCODE)
    SELECT t.Seq,pp.ModelCode,SUBSTRING(b.InternalLotNo,12,1),CONVERT(numeric(18,0),b.EffectiveQty),
           RIGHT(LEFT(b.InternalLotNo,6),2)+N'/'+SUBSTRING(b.InternalLotNo,3,2)+N'/'+LEFT(b.InternalLotNo,2),
           b.PartNo,b.InternalLotNo+RIGHT(N'0000'+CONVERT(nvarchar(20),CONVERT(bigint,b.EffectiveQty)),4),N'',N'',N'',b.QrPayload
    FROM (SELECT T.C.value('for $i in . return count(../i[. << $i]) + 1','int') AS Seq,LTRIM(RTRIM(T.C.value('.','nvarchar(120)'))) AS Qr
          FROM @Xml.nodes('/r/i') T(C)) t
    JOIN MES.vw_FVN_FgCartonBalance b ON b.SiteCode=@SiteCode AND b.QrPayload=t.Qr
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
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion='311';
GO
