/*
  392 packaging master reconciliation (READ ONLY).
  Compare each legacy component pack-spec row with the 385 conversion recorded in
  FVN_PackagingSpec. No persistent objects or business data are modified.
  Run on a DB copy where migrations 384 and 385 exist.
*/
SET NOCOUNT ON;
IF OBJECT_ID(N'MES.FVN_ComponentPackSpec',N'U') IS NULL
   OR OBJECT_ID(N'MES.FVN_PackagingSpec',N'U') IS NULL
    THROW 67920,N'Reconciliation requires both component and unified packaging tables.',1;

;WITH SourceRows AS
(
    SELECT c.PackSpecId,c.SiteCode,c.PartNo,ISNULL(LTRIM(RTRIM(c.SupplierCode)),N'') AS SupplierCode,
           c.PackQty,c.MaxCloseQty,c.IsActive,c.CreatedAtUtc,
           LEFT(COALESCE(NULLIF(LTRIM(RTRIM(ip.UnitMeas)),N''),N'PCS'),20) AS ExpectedUom,
           CASE WHEN c.MaxCloseQty IS NOT NULL AND c.PackQty>0 AND c.MaxCloseQty>=c.PackQty
                     AND c.MaxCloseQty/c.PackQty=FLOOR(c.MaxCloseQty/c.PackQty)
                     AND c.MaxCloseQty/c.PackQty<=2147483647
                THEN CONVERT(int,c.MaxCloseQty/c.PackQty) END AS ExpectedCartonsPerPallet
    FROM MES.FVN_ComponentPackSpec c
    LEFT JOIN IFS.FVN_InventoryPart ip
      ON ip.SiteCode=UPPER(LTRIM(RTRIM(c.SiteCode))) AND ip.PartNo=LTRIM(RTRIM(c.PartNo))
), Matched AS
(
    SELECT s.*,
           p.PackagingSpecId,p.SpecCode,p.SpecVersion,p.Uom,p.UnitsPerCarton,p.CartonsPerPallet,
           p.MaxCloseQty AS UnifiedMaxCloseQty,p.IsActive AS UnifiedIsActive,
           CASE WHEN p.PackagingSpecId IS NULL THEN 0 ELSE 1 END AS HasConvertedRow,
           CASE WHEN p.PackagingSpecId IS NULL THEN 1 ELSE 0 END AS MissingConvertedRow,
           CASE WHEN p.PackagingSpecId IS NOT NULL AND
                     (p.SiteCode<>UPPER(LTRIM(RTRIM(s.SiteCode))) OR p.PartNo<>LTRIM(RTRIM(s.PartNo))
                      OR p.SupplierCode<>s.SupplierCode OR p.LabelCategory<>'COMPONENT'
                      OR p.UnitsPerCarton<>s.PackQty OR ISNULL(p.MaxCloseQty,-1)<>ISNULL(s.MaxCloseQty,-1)
                      OR ISNULL(p.CartonsPerPallet,-1)<>ISNULL(s.ExpectedCartonsPerPallet,-1)
                      OR p.Uom<>s.ExpectedUom OR p.IsActive<>s.IsActive)
                THEN 1 ELSE 0 END AS HasFieldDifference,
           CASE WHEN s.PackQty<=0 OR NULLIF(LTRIM(RTRIM(s.PartNo)),N'') IS NULL THEN 1 ELSE 0 END AS SourceNeedsReview
    FROM SourceRows s
    OUTER APPLY
    (
        SELECT TOP(1) x.*
        FROM MES.FVN_PackagingSpec x
        WHERE x.SiteCode=UPPER(LTRIM(RTRIM(s.SiteCode))) AND x.PartNo=LTRIM(RTRIM(s.PartNo))
          AND x.LabelCategory='COMPONENT' AND x.SupplierCode=s.SupplierCode
          AND x.Notes LIKE N'%Converted from MES.FVN_ComponentPackSpec PackSpecId='+CONVERT(nvarchar(20),s.PackSpecId)+N'%'
        ORDER BY x.PackagingSpecId DESC
    ) p
)
SELECT PackSpecId,SiteCode,PartNo,SupplierCode,IsActive AS SourceIsActive,
       PackQty AS SourcePackQty,ExpectedUom,MaxCloseQty AS SourceMaxCloseQty,
       ExpectedCartonsPerPallet,PackagingSpecId,SpecCode,SpecVersion,Uom AS UnifiedUom,
       UnitsPerCarton,CartonsPerPallet,UnifiedMaxCloseQty,UnifiedIsActive,
       HasConvertedRow,MissingConvertedRow,HasFieldDifference,SourceNeedsReview,
       CASE WHEN SourceNeedsReview=1 THEN N'SOURCE_INVALID_OR_INCOMPLETE'
            WHEN MissingConvertedRow=1 THEN N'MISSING_385_CONVERSION'
            WHEN HasFieldDifference=1 THEN N'FIELD_DIFFERENCE'
            ELSE N'MATCH' END AS ReconciliationStatus
FROM Matched
ORDER BY SiteCode,PartNo,SupplierCode,PackSpecId;

/* Target rows with no legacy source-note mapping may be intentional manual specs; review separately. */
SELECT p.PackagingSpecId,p.SiteCode,p.PartNo,p.SupplierCode,p.SpecCode,p.SpecVersion,
       p.Uom,p.UnitsPerCarton,p.CartonsPerPallet,p.MaxCloseQty,p.IsActive,p.EffectiveFromUtc,p.EffectiveToUtc,p.Notes
FROM MES.FVN_PackagingSpec p
WHERE p.LabelCategory='COMPONENT'
  AND (p.Notes IS NULL OR p.Notes NOT LIKE N'%Converted from MES.FVN_ComponentPackSpec PackSpecId=%')
ORDER BY p.SiteCode,p.PartNo,p.SupplierCode,p.PackagingSpecId;
