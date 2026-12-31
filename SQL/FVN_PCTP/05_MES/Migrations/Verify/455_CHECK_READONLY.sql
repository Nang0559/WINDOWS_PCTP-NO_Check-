/* CHỈ ĐỌC. Chạy trước và sau 455. */
DECLARE @Hu nvarchar(100)=N'TEM-261226A001SA00JS-28';

/* 1) Trước: A=0,B=0,GuardCount=3. Sau: A=1,B=1,GuardCount=2, IsDisabled=0. */
SELECT DB_NAME() AS Db,
 SIGN(CHARINDEX(N'/*M455A*/',m.definition)) AS PatchA_Guard,
 SIGN(CHARINDEX(N'/*M455B*/',m.definition)) AS PatchB_Lifecycle,
 (LEN(m.definition)-LEN(REPLACE(m.definition,N'phải tách HU trước',N'')))/LEN(N'phải tách HU trước') AS GuardCount,
 t.is_disabled AS IsDisabled,t.modify_date,
 (SELECT COUNT(*) FROM MES.FVN_SchemaMigration WHERE MigrationVersion='455') AS Migration455
FROM sys.triggers t JOIN sys.sql_modules m ON m.object_id=t.object_id
WHERE t.object_id=OBJECT_ID(N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'TR');

/* 2) Thùng test. Sau khi dùng 50/100: Consumed=50, WipRemaining=50, Lifecycle=RESERVED, LabelRemaining=50. */
SELECT h.ContainerCode,h.HandlingUnitStatus,lc.LifecycleState,b.LotNo,b.PackedQty,b.ConsumedQty,b.WipRemainingQty,
 r.RemainingQty AS LabelRemaining,r.CreatedAtUtc AS RelabelAtUtc,LEFT(h.QrPayload,6) AS QrPrefix
FROM MES.FVN_HandlingUnit h
LEFT JOIN MES.FVN_HandlingUnitLifecycle lc ON lc.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitRelabel r ON r.HandlingUnitId=h.HandlingUnitId AND r.NewLabelId=h.LabelId
WHERE h.ContainerCode=@Hu;

/* 3) Thùng còn hàng vẫn mang tem JSON FVN|. Về 0 thì mới nên chặn hẳn FVN| ở màn tiêu hao. */
SELECT h.SiteCode,COUNT(DISTINCT h.HandlingUnitId) AS HuConHang_TemFvnJson
FROM MES.FVN_HandlingUnit h
JOIN MES.vw_FVN_HandlingUnitWipBalance b ON b.HandlingUnitId=h.HandlingUnitId
WHERE h.QrPayload LIKE N'FVN|%' AND h.HandlingUnitStatus='SEALED' AND (b.WipRemainingQty>0 OR b.PartNotIssuedQty>0)
GROUP BY h.SiteCode;
