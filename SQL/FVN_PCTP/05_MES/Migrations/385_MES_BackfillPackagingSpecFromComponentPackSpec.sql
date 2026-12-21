/* 385 - Chuyển đổi dữ liệu cấu hình tem linh kiện: MES.FVN_ComponentPackSpec -> MES.FVN_PackagingSpec (UNIFIED_LABEL_STANDARD §2.3).
   Đặc điểm:
     - Additive & idempotent: không sửa/xóa MES.FVN_ComponentPackSpec (luồng PO cũ vẫn đọc bảng này cho tới khi cutover C#).
     - SpecCode xác định (deterministic) tối đa 40 ký tự (khớp FvnLabelCodec.MaxPackageSpecLength = 40); nếu vượt 40 ký tự thì gắn
       hậu tố băm SHA-256 8 ký tự hex để không bao giờ va chạm giữa hai PartNo có chung tiền tố.
     - Uom lấy từ IFS.FVN_InventoryPart.UnitMeas; nếu thiếu/trống thì fallback 'PCS' và LIỆT KÊ rõ trong result set kiểm tra.
     - CartonsPerPallet chỉ điền khi MaxCloseQty chia hết cho PackQty thành số nguyên; ngược lại giữ NULL và bảo toàn nguyên giá trị MaxCloseQty.
     - Bỏ qua (và liệt kê) các dòng có SiteCode không có trong dbo.FVN_PCTPSite hoặc PackQty <= 0.
     - SQL Server 2016 SP1 (compat >= 130). Yêu cầu migration 384. CHƯA chạy thử trên SQL Server. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66980,N'Migration 385 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='384')
    THROW 66981,N'Cần migration 384 trước 385.',1;
IF OBJECT_ID(N'MES.FVN_ComponentPackSpec',N'U') IS NULL OR OBJECT_ID(N'MES.FVN_PackagingSpec',N'U') IS NULL
    THROW 66982,N'Thiếu MES.FVN_ComponentPackSpec hoặc MES.FVN_PackagingSpec.',1;
GO

/* Đặt @DryRun = 1 để xem trước kết quả mà không ghi dữ liệu. */
DECLARE @DryRun bit = 0;

CREATE TABLE #Stage
(
    PackSpecId       bigint NOT NULL PRIMARY KEY,
    SiteCode         nvarchar(30)  NOT NULL,
    SupplierCode     nvarchar(60)  NOT NULL,
    PartNo           nvarchar(100) NOT NULL,
    SpecCode         nvarchar(40)  NOT NULL,
    SpecVersion      nvarchar(40)  NOT NULL,
    Uom              nvarchar(20)  NOT NULL,
    UsedDefaultUom   bit           NOT NULL,
    UnitsPerCarton   decimal(19,6) NOT NULL,
    CartonsPerPallet int           NULL,
    MaxCloseQty      decimal(19,6) NULL,
    EffectiveFromUtc datetime2(3)  NOT NULL,
    IsActive         bit           NOT NULL,
    SkipReason       nvarchar(200) NULL
);

INSERT #Stage
(
    PackSpecId,SiteCode,SupplierCode,PartNo,SpecCode,SpecVersion,Uom,UsedDefaultUom,
    UnitsPerCarton,CartonsPerPallet,MaxCloseQty,EffectiveFromUtc,IsActive,SkipReason
)
SELECT
    c.PackSpecId,
    UPPER(LTRIM(RTRIM(c.SiteCode))),
    ISNULL(LTRIM(RTRIM(c.SupplierCode)),N''),
    LTRIM(RTRIM(c.PartNo)),
    CASE
        WHEN LEN(raw.RawCode)<=40 THEN raw.RawCode
        ELSE LEFT(raw.RawCode,31)+N'-'+UPPER(CONVERT(varchar(8),HASHBYTES('SHA2_256',CONVERT(varbinary(400),raw.RawCode)),2))
    END,
    N'1.0',
    LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N''),N'PCS'),20),
    CASE WHEN NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N'') IS NULL THEN 1 ELSE 0 END,
    c.PackQty,
    CASE WHEN c.MaxCloseQty IS NOT NULL AND c.PackQty>0 AND c.MaxCloseQty>=c.PackQty
              AND (c.MaxCloseQty / c.PackQty)=FLOOR(c.MaxCloseQty / c.PackQty)
              AND (c.MaxCloseQty / c.PackQty)<=2147483647
         THEN CONVERT(int,c.MaxCloseQty / c.PackQty)
         ELSE NULL END,
    c.MaxCloseQty,
    c.CreatedAtUtc,
    c.IsActive,
    CASE
        WHEN ps.SiteCode IS NULL THEN N'SiteCode không tồn tại trong dbo.FVN_PCTPSite'
        WHEN c.PackQty<=0 THEN N'PackQty <= 0'
        WHEN NULLIF(LTRIM(RTRIM(c.PartNo)),N'') IS NULL THEN N'PartNo trống'
        ELSE NULL
    END
FROM MES.FVN_ComponentPackSpec c
LEFT JOIN dbo.FVN_PCTPSite ps ON ps.SiteCode=UPPER(LTRIM(RTRIM(c.SiteCode)))
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode=UPPER(LTRIM(RTRIM(c.SiteCode))) AND ip.PartNo=LTRIM(RTRIM(c.PartNo))
CROSS APPLY (
    SELECT CONCAT(
        N'COMP-',
        CASE WHEN ISNULL(LTRIM(RTRIM(c.SupplierCode)),N'')=N'' THEN N'ALL' ELSE UPPER(LTRIM(RTRIM(c.SupplierCode))) END,
        N'-',
        LTRIM(RTRIM(c.PartNo))
    ) AS RawCode
) raw;

/* Kiểm tra chống va chạm SpecCode sau khi chuẩn hóa. */
IF EXISTS(SELECT SiteCode,SpecCode,SpecVersion FROM #Stage WHERE SkipReason IS NULL GROUP BY SiteCode,SpecCode,SpecVersion HAVING COUNT(*)>1)
BEGIN
    SELECT SiteCode,SpecCode,SpecVersion,COUNT(*) AS DuplicateCount
    FROM #Stage WHERE SkipReason IS NULL
    GROUP BY SiteCode,SpecCode,SpecVersion HAVING COUNT(*)>1;
    THROW 66983,N'Phát hiện trùng SpecCode sau chuẩn hóa; dừng chuyển đổi.',1;
END;

DECLARE @Inserted int=0,@Skipped int=(SELECT COUNT(*) FROM #Stage WHERE SkipReason IS NOT NULL);

IF @DryRun=0
BEGIN
    BEGIN TRY
        BEGIN TRANSACTION;
        INSERT MES.FVN_PackagingSpec
        (
            SiteCode,SpecCode,SpecVersion,PartNo,LabelCategory,SupplierCode,CustomerCode,Uom,
            UnitsPerCarton,CartonsPerPallet,MinCloseQty,MaxCloseQty,
            AllowPartialCarton,AllowMultiLotCarton,AllowMultiLotPallet,
            EffectiveFromUtc,EffectiveToUtc,IsActive,Notes,CreatedBy
        )
        SELECT
            s.SiteCode,s.SpecCode,s.SpecVersion,s.PartNo,'COMPONENT',s.SupplierCode,N'',s.Uom,
            s.UnitsPerCarton,s.CartonsPerPallet,NULL,s.MaxCloseQty,
            1,0,1,
            s.EffectiveFromUtc,NULL,s.IsActive,
            CONCAT(N'Converted from MES.FVN_ComponentPackSpec PackSpecId=',CONVERT(nvarchar(20),s.PackSpecId)),
            N'MIGRATION-385'
        FROM #Stage s
        WHERE s.SkipReason IS NULL
          AND NOT EXISTS(SELECT 1 FROM MES.FVN_PackagingSpec p
                         WHERE p.SiteCode=s.SiteCode AND p.SpecCode=s.SpecCode AND p.SpecVersion=s.SpecVersion)
          AND NOT EXISTS(SELECT 1 FROM MES.FVN_PackagingSpec p2
                         WHERE p2.SiteCode=s.SiteCode AND p2.PartNo=s.PartNo AND p2.LabelCategory='COMPONENT'
                           AND p2.SupplierCode=s.SupplierCode AND p2.IsActive=s.IsActive);
        SET @Inserted=@@ROWCOUNT;

        IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='385')
            INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
            VALUES('385',N'Backfill MES.FVN_PackagingSpec from MES.FVN_ComponentPackSpec');
        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;

/* Báo cáo đối soát sau chuyển đổi */
SELECT @DryRun AS DryRun,
       (SELECT COUNT(*) FROM #Stage) AS SourceRows,
       @Inserted AS InsertedRows,
       @Skipped AS SkippedRows,
       (SELECT COUNT(*) FROM #Stage WHERE SkipReason IS NULL AND UsedDefaultUom=1) AS DefaultedToPcsCount,
       (SELECT COUNT(*) FROM #Stage WHERE SkipReason IS NULL AND MaxCloseQty IS NOT NULL AND CartonsPerPallet IS NULL) AS NonMultiplePalletCount;

SELECT PackSpecId,SiteCode,SupplierCode,PartNo,SkipReason FROM #Stage WHERE SkipReason IS NOT NULL ORDER BY PackSpecId;
SELECT PackSpecId,SiteCode,SupplierCode,PartNo,SpecCode,Uom,UnitsPerCarton,MaxCloseQty
FROM #Stage WHERE SkipReason IS NULL AND UsedDefaultUom=1 ORDER BY PackSpecId;

DROP TABLE #Stage;
GO
