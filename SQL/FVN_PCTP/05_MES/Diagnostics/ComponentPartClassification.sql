/*
 Diagnostics for migration 194 (read-only). Chay trong FVN_PCTP TRUOC va SAU khi ap dung 194.
 Muc dich: xac nhan AccountingGroup / TypeCodeDb trong IFS.FVN_InventoryPart du de phan biet linh kien va ban thanh pham.
*/
SET NOCOUNT ON;

/* 1. Phan bo AccountingGroup x TypeCodeDb trong mirror IFS (tim gia tri la / NULL / mau thuan). */
SELECT ip.SiteCode, ip.AccountingGroup, ip.TypeCodeDb, COUNT(*) AS Parts
FROM IFS.FVN_InventoryPart ip
GROUP BY ip.SiteCode, ip.AccountingGroup, ip.TypeCodeDb
ORDER BY ip.SiteCode, ip.AccountingGroup, ip.TypeCodeDb;

/* 2. Part trong BOM cua san pham dang xem: phan loai hieu luc (chi chay duoc sau 194). Doi @Site/@Product. */
DECLARE @Site nvarchar(30) = N'VN2W', @Product nvarchar(100) = N'22010-K1Y-J110';
SELECT c.ComponentPartNo, ip.Description, ip.AccountingGroup, ip.TypeCodeDb,
       CASE WHEN OBJECT_ID(N'MES.vw_FVN_ComponentPartClassification', N'V') IS NULL THEN NULL END AS NoteBefore194
FROM IFS.FVN_BomComponent c
LEFT JOIN IFS.FVN_InventoryPart ip ON ip.SiteCode = c.ComponentContract AND ip.PartNo = c.ComponentPartNo
WHERE c.SiteCode = @Site AND c.PartNo = @Product
  AND (c.EffectiveOutDate IS NULL OR c.EffectiveOutDate >= SYSUTCDATETIME())
ORDER BY c.ComponentPartNo;

IF OBJECT_ID(N'MES.vw_FVN_ComponentPartClassification', N'V') IS NOT NULL
BEGIN
    /* 3. Phan loai hieu luc + ly do cua cac component tren. */
    EXEC (N'SELECT v.PartNo, v.Description, v.AccountingGroup, v.TypeCodeDb, v.HasEffectiveBom, v.EffectiveSupplyMode,
                   v.EffectiveSourceAreaCode, v.Reason, v.NeedsReview
            FROM MES.vw_FVN_ComponentPartClassification v
            WHERE v.SiteCode = @S AND v.PartNo IN (SELECT c.ComponentPartNo FROM IFS.FVN_BomComponent c
                                                    WHERE c.SiteCode = @S AND c.PartNo = @P)
            ORDER BY v.PartNo', N'@S nvarchar(30), @P nvarchar(100)', @S = @Site, @P = @Product);

    /* 4. Part can ra soat: nhom BUY nhung co BOM (co the la BTP bi khai sai nhom) hoac nhom MAKE nhung khong co BOM. */
    SELECT TOP (200) SiteCode, PartNo, Description, AccountingGroup, TypeCodeDb, HasEffectiveBom, EffectiveSupplyMode
    FROM MES.vw_FVN_ComponentPartClassification WHERE NeedsReview = 1 ORDER BY SiteCode, PartNo;

    /* 5. Part co AccountingGroup chua cau hinh / NULL. */
    SELECT TOP (200) SiteCode, PartNo, AccountingGroup, TypeCodeDb
    FROM MES.vw_FVN_ComponentPartClassification WHERE Reason = 'GROUP_NOT_CONFIGURED' ORDER BY SiteCode, PartNo;
END;
