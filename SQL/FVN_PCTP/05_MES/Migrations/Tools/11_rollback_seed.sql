/* Chi xoa nhung gi 10_seed da chen. Tu choi neu da co lenh SX dung du lieu. CHUA CHAY. */
SET NOCOUNT ON; SET XACT_ABORT ON;
DECLARE @ConfirmProd sysname=NULL;
DECLARE @Site nvarchar(30)=N'VN2W', @Part nvarchar(100)=N'2210A-K0S-V003';
IF DB_NAME() NOT IN(N'FVN_PCTP_QA',N'FVN_PCTP') THROW 64520,'Sai database.',1;
IF DB_NAME()=N'FVN_PCTP' AND ISNULL(@ConfirmProd,N'')<>N'FVN_PCTP' THROW 64521,'Chua xac nhan production.',1;
IF OBJECT_ID(N'MES.FVN_SeedLog_2210A',N'U') IS NULL THROW 64522,'Khong co log seed.',1;
BEGIN TRANSACTION;
IF EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder WITH(UPDLOCK,HOLDLOCK) WHERE SiteCode=@Site AND ProductPartNo=@Part)
 THROW 64523,'Da co lenh SX cua Part: khong xoa cau hinh. Xu ly lenh truoc.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SeedLog_2210A WHERE TableName=N'FVN_LotDefaultGear' AND RolledBackAtUtc IS NULL)
 AND EXISTS(SELECT 1 FROM MES.FVN_ProductionOrder WHERE SiteCode=@Site AND LEN(ShiftCode)=1)
 THROW 64524,'Con lenh ca 1 ky tu o Site dung gear mac dinh.',1;
DELETE s FROM MES.FVN_ProductionRoutingStep s JOIN MES.FVN_SeedLog_2210A g ON g.RoutingId=s.RoutingId
 WHERE g.TableName=N'FVN_ProductionRoutingStep' AND g.RolledBackAtUtc IS NULL;
DELETE r FROM MES.FVN_ProductionRouting r JOIN MES.FVN_SeedLog_2210A g ON g.RoutingId=r.RoutingId
 WHERE g.TableName=N'FVN_ProductionRouting' AND g.RolledBackAtUtc IS NULL;
IF EXISTS(SELECT 1 FROM MES.FVN_SeedLog_2210A WHERE TableName=N'FVN_ProductionPartPolicy' AND RolledBackAtUtc IS NULL)
 DELETE MES.FVN_ProductionPartPolicy WHERE SiteCode=@Site AND PartNo=@Part;
IF EXISTS(SELECT 1 FROM MES.FVN_SeedLog_2210A WHERE TableName=N'FVN_LotDefaultGear' AND RolledBackAtUtc IS NULL)
 DELETE MES.FVN_LotDefaultGear WHERE SiteCode=@Site;
UPDATE MES.FVN_SeedLog_2210A SET RolledBackAtUtc=SYSUTCDATETIME() WHERE RolledBackAtUtc IS NULL;
COMMIT;
