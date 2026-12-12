/*
 Migration 206: stocktake controls (follow-up to 204/205).
 1. Warehouse freeze  - MES.usp_FVN_Stocktake_Freeze / _Unfreeze. While a stocktake is frozen, a trigger on MES.FVN_InventoryTransaction
    refuses every ledger movement touching a Location of the frozen Area/Warehouse until someone with permission reopens it.
    ApproveAndPost holds the freeze row, so the drift check and the posting can no longer be interleaved with another movement.
 2. SQL-side permission - every stocktake procedure resolves @ActorCode to SEC.UserAccount and re-checks function/action + Area/Warehouse
    data scope (mirror of UserSession.HasDataScope). New functions: WAREHOUSE.STOCKTAKE_FREEZE, WAREHOUSE.STOCKTAKE_UPLOAD, WAREHOUSE.STOCKTAKE_POLICY.
    Submit and Cancel keep action EDIT (unchanged).
 3. Variance policy - MES.FVN_StocktakePolicy: recount when variance exceeds X% (or X units), mandatory reason at the approval step.
    Blind count stays intact: the counter only sees "recount required", the reviewer supplies the reason when the variance is visible.
 4. Operations - Excel count import (table-valued parameter), bulk "confirm match" for uncounted lines, bulk variance reasons.
 Prerequisites: 204, 205, SEC schema (037). SQL Server 2016 RTM, compatibility level 130. No CREATE OR ALTER.
 NOT EXECUTED: written from code review; apply on a copy of FVN_PCTP first. Rollback: Rollback/206_ROLLBACK.sql.
 Limit: only the MES ledger (MES.FVN_InventoryTransaction) is frozen. @ActorCode is still supplied by the client; the SQL check proves that the
 named account holds the right, not that the caller really is that account (the application uses one SQL login).
*/
SET NOCOUNT ON;
SET XACT_ABORT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 58490,N'Migration 206 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='204') THROW 58491,N'Cần migration 204.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='205') THROW 58492,N'Cần migration 205.',1;
IF OBJECT_ID(N'SEC.UserAccount',N'U') IS NULL OR OBJECT_ID(N'SEC.UserRole',N'U') IS NULL OR OBJECT_ID(N'SEC.Role',N'U') IS NULL OR OBJECT_ID(N'SEC.RoleFunctionPermission',N'U') IS NULL OR OBJECT_ID(N'SEC.RoleDataScope',N'U') IS NULL OR OBJECT_ID(N'SEC.UserDataScope',N'U') IS NULL OR OBJECT_ID(N'SEC.UserFunctionOverride',N'U') IS NULL OR OBJECT_ID(N'SEC.FunctionCatalog',N'U') IS NULL OR OBJECT_ID(N'SEC.ActionCatalog',N'U') IS NULL
 THROW 58493,N'Thiếu schema SEC (037): cần UserAccount, UserRole, Role, RoleFunctionPermission, RoleDataScope, UserDataScope, UserFunctionOverride, FunctionCatalog, ActionCatalog; không thể kiểm quyền phía SQL.',1;
IF OBJECT_ID(N'MES.FVN_InventoryTransaction',N'U') IS NULL THROW 58494,N'Thiếu MES.FVN_InventoryTransaction.',1;
GO
/* ---------- 1. Policy ---------- */
IF OBJECT_ID(N'MES.FVN_StocktakePolicy',N'U') IS NULL
CREATE TABLE MES.FVN_StocktakePolicy
(
 PolicyId int IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_StocktakePolicy PRIMARY KEY,
 SiteCode nvarchar(30) NOT NULL,
 AreaCode varchar(8) NOT NULL,
 RecountThresholdPct decimal(9,4) NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_Pct DEFAULT(2),
 RecountThresholdQty decimal(19,6) NULL,
 ReasonRequiredAbovePct decimal(9,4) NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_Reason DEFAULT(0),
 RequireFreeze bit NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_Freeze DEFAULT(1),
 RecountByDifferentPerson bit NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_Diff DEFAULT(1),
 EnforceSqlPermission bit NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_Perm DEFAULT(1),
 UpdatedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_StocktakePolicy_At DEFAULT(SYSUTCDATETIME()),
 UpdatedBy nvarchar(100) NULL,
 CONSTRAINT UQ_FVN_StocktakePolicy_Scope UNIQUE(SiteCode,AreaCode),
 CONSTRAINT FK_FVN_StocktakePolicy_Site FOREIGN KEY(SiteCode) REFERENCES dbo.FVN_PCTPSite(SiteCode),
 CONSTRAINT CK_FVN_StocktakePolicy_Area CHECK(AreaCode IN('*','PART','WIP','FG')),
 CONSTRAINT CK_FVN_StocktakePolicy_Values CHECK(RecountThresholdPct>=0 AND RecountThresholdPct<=1000
  AND ReasonRequiredAbovePct>=0 AND ReasonRequiredAbovePct<=1000 AND (RecountThresholdQty IS NULL OR RecountThresholdQty>0))
);
GO
INSERT MES.FVN_StocktakePolicy(SiteCode,AreaCode,UpdatedBy)
SELECT s.SiteCode,'*',N'MIGRATION_206' FROM dbo.FVN_PCTPSite s
WHERE s.IsActive=1 AND NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakePolicy p WHERE p.SiteCode=s.SiteCode AND p.AreaCode='*');
GO
IF OBJECT_ID(N'MES.fn_FVN_StocktakePolicy',N'IF') IS NULL EXEC(N'CREATE FUNCTION MES.fn_FVN_StocktakePolicy(@SiteCode nvarchar(30),@AreaCode varchar(8)) RETURNS TABLE AS RETURN SELECT 1 AS X;');
GO
ALTER FUNCTION MES.fn_FVN_StocktakePolicy(@SiteCode nvarchar(30),@AreaCode varchar(8))
RETURNS TABLE
AS
RETURN
 SELECT TOP (1) x.RecountThresholdPct,x.RecountThresholdQty,x.ReasonRequiredAbovePct,x.RequireFreeze,x.RecountByDifferentPerson,x.EnforceSqlPermission
 FROM
 (
  SELECT p.RecountThresholdPct,p.RecountThresholdQty,p.ReasonRequiredAbovePct,p.RequireFreeze,p.RecountByDifferentPerson,p.EnforceSqlPermission,
   CASE WHEN p.AreaCode=@AreaCode THEN 0 ELSE 1 END AS ord
  FROM MES.FVN_StocktakePolicy p WHERE p.SiteCode=@SiteCode AND p.AreaCode IN(@AreaCode,'*')
  UNION ALL
  -- Built-in defaults when a Site has no policy row.
  SELECT CAST(2 AS decimal(9,4)),CAST(NULL AS decimal(19,6)),CAST(0 AS decimal(9,4)),CAST(1 AS bit),CAST(1 AS bit),CAST(1 AS bit),2
 ) x
 ORDER BY x.ord;
GO
/* ---------- 2. Line / event / freeze structures ---------- */
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'CountPass') IS NULL
 ALTER TABLE MES.FVN_StocktakeLine ADD CountPass tinyint NOT NULL CONSTRAINT DF_FVN_StocktakeLine_CountPass DEFAULT(0);
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'FirstCountedQty') IS NULL ALTER TABLE MES.FVN_StocktakeLine ADD FirstCountedQty decimal(19,6) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'FirstCountedBy') IS NULL ALTER TABLE MES.FVN_StocktakeLine ADD FirstCountedBy nvarchar(100) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'VarianceReason') IS NULL ALTER TABLE MES.FVN_StocktakeLine ADD VarianceReason nvarchar(1000) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'VarianceReasonBy') IS NULL ALTER TABLE MES.FVN_StocktakeLine ADD VarianceReasonBy nvarchar(100) NULL;
IF COL_LENGTH(N'MES.FVN_StocktakeLine',N'VarianceReasonAtUtc') IS NULL ALTER TABLE MES.FVN_StocktakeLine ADD VarianceReasonAtUtc datetime2(3) NULL;
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_StocktakeEvent_Type' AND parent_object_id=OBJECT_ID(N'MES.FVN_StocktakeEvent') AND definition LIKE N'%CONFIRMED_MATCH%')
BEGIN
 IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE name=N'CK_FVN_StocktakeEvent_Type' AND parent_object_id=OBJECT_ID(N'MES.FVN_StocktakeEvent'))
  ALTER TABLE MES.FVN_StocktakeEvent DROP CONSTRAINT CK_FVN_StocktakeEvent_Type;
 ALTER TABLE MES.FVN_StocktakeEvent ADD CONSTRAINT CK_FVN_StocktakeEvent_Type
  CHECK(EventType IN('CREATED','COUNTED','SUBMITTED','REJECTED','REOPENED','APPROVED','POSTED','CANCELLED','REBASED','LINE_ADDED',
   'FROZEN','UNFROZEN','IMPORTED','CONFIRMED_MATCH','REASON_SET'));
END;
GO
IF OBJECT_ID(N'MES.FVN_StocktakeFreeze',N'U') IS NULL
CREATE TABLE MES.FVN_StocktakeFreeze
(
 FreezeId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_StocktakeFreeze PRIMARY KEY,
 StocktakeId bigint NOT NULL,
 SiteCode nvarchar(30) NOT NULL,
 AreaCode varchar(8) NOT NULL,
 WarehouseId int NULL,
 FrozenAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_StocktakeFreeze_At DEFAULT(SYSUTCDATETIME()),
 FrozenBy nvarchar(100) NOT NULL,
 FreezeReason nvarchar(1000) NULL,
 UnfrozenAtUtc datetime2(3) NULL,
 UnfrozenBy nvarchar(100) NULL,
 UnfreezeReason nvarchar(1000) NULL,
 CONSTRAINT FK_FVN_StocktakeFreeze_Header FOREIGN KEY(StocktakeId) REFERENCES MES.FVN_StocktakeHeader(StocktakeId),
 CONSTRAINT CK_FVN_StocktakeFreeze_Release CHECK((UnfrozenAtUtc IS NULL AND UnfrozenBy IS NULL) OR (UnfrozenAtUtc IS NOT NULL AND UnfrozenBy IS NOT NULL))
);
GO
IF NOT EXISTS(SELECT 1 FROM sys.indexes WHERE name=N'UX_FVN_StocktakeFreeze_Active' AND object_id=OBJECT_ID(N'MES.FVN_StocktakeFreeze'))
 CREATE UNIQUE INDEX UX_FVN_StocktakeFreeze_Active ON MES.FVN_StocktakeFreeze(StocktakeId) WHERE UnfrozenAtUtc IS NULL;
GO
IF OBJECT_ID(N'MES.FVN_StocktakeImportBatch',N'U') IS NULL
CREATE TABLE MES.FVN_StocktakeImportBatch
(
 ImportBatchId bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_StocktakeImportBatch PRIMARY KEY,
 StocktakeId bigint NOT NULL,
 FileName nvarchar(260) NULL,
 RowCountInFile int NOT NULL,
 AppliedCount int NOT NULL,
 RejectedCount int NOT NULL,
 ImportedBy nvarchar(100) NOT NULL,
 ImportedAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_StocktakeImportBatch_At DEFAULT(SYSUTCDATETIME()),
 CONSTRAINT FK_FVN_StocktakeImportBatch_Header FOREIGN KEY(StocktakeId) REFERENCES MES.FVN_StocktakeHeader(StocktakeId)
);
GO
IF TYPE_ID(N'MES.FVN_StocktakeCountImportRow') IS NULL
 CREATE TYPE MES.FVN_StocktakeCountImportRow AS TABLE
 (
  RowNo int NOT NULL PRIMARY KEY,
  LocationNo nvarchar(100) NOT NULL,
  PartNo nvarchar(100) NOT NULL,
  LotNo nvarchar(120) NOT NULL,
  StockState varchar(16) NULL,
  CountedQty decimal(19,6) NOT NULL,
  Note nvarchar(500) NULL
 );
GO
IF TYPE_ID(N'MES.FVN_StocktakeLineIdList') IS NULL
 CREATE TYPE MES.FVN_StocktakeLineIdList AS TABLE(StocktakeLineId bigint NOT NULL PRIMARY KEY);
GO
IF TYPE_ID(N'MES.FVN_StocktakeLineReason') IS NULL
 CREATE TYPE MES.FVN_StocktakeLineReason AS TABLE(StocktakeLineId bigint NOT NULL PRIMARY KEY,Reason nvarchar(1000) NOT NULL);
GO
/* ---------- 3. SQL-side access control (mirror of UserSession) ---------- */
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_EffectiveScope',N'IF') IS NULL EXEC(N'CREATE FUNCTION MES.fn_FVN_Stocktake_EffectiveScope(@UserId bigint,@FunctionCode varchar(100)) RETURNS TABLE AS RETURN SELECT 1 AS X;');
GO
ALTER FUNCTION MES.fn_FVN_Stocktake_EffectiveScope(@UserId bigint,@FunctionCode varchar(100))
RETURNS TABLE
AS
RETURN
 -- Same effective policy as UserSession.EffectivePolicy: a user policy for the function is the complete allow-list;
 -- otherwise the role scopes apply; an account-wide SITE grant adds to the role policy.
 SELECT u.ScopeType,u.ScopeValue,u.SiteCode,u.IsAllowed
 FROM SEC.UserDataScope u
 WHERE u.UserId=@UserId
  AND (NULLIF(LTRIM(RTRIM(u.FunctionCode)),N'') IS NULL OR u.FunctionCode=@FunctionCode)
  AND NOT (NULLIF(LTRIM(RTRIM(u.FunctionCode)),N'') IS NULL AND u.ScopeType='SITE')
 UNION ALL
 SELECT rs.ScopeType,rs.ScopeValue,rs.SiteCode,rs.IsAllowed
 FROM SEC.UserRole ur
 JOIN SEC.Role r ON r.RoleId=ur.RoleId AND r.IsActive=1
 JOIN SEC.RoleDataScope rs ON rs.RoleId=r.RoleId
 WHERE ur.UserId=@UserId
  AND (NULLIF(LTRIM(RTRIM(rs.FunctionCode)),N'') IS NULL OR rs.FunctionCode=@FunctionCode)
  AND NOT EXISTS(SELECT 1 FROM SEC.UserDataScope u2 WHERE u2.UserId=@UserId
   AND (NULLIF(LTRIM(RTRIM(u2.FunctionCode)),N'') IS NULL OR u2.FunctionCode=@FunctionCode)
   AND NOT (NULLIF(LTRIM(RTRIM(u2.FunctionCode)),N'') IS NULL AND u2.ScopeType='SITE'))
 UNION ALL
 SELECT g.ScopeType,g.ScopeValue,g.SiteCode,g.IsAllowed
 FROM SEC.UserDataScope g
 WHERE g.UserId=@UserId AND NULLIF(LTRIM(RTRIM(g.FunctionCode)),N'') IS NULL AND g.ScopeType='SITE'
  AND (g.IsAllowed=0 OR NOT EXISTS(SELECT 1 FROM SEC.UserDataScope u3 WHERE u3.UserId=@UserId
   AND (NULLIF(LTRIM(RTRIM(u3.FunctionCode)),N'') IS NULL OR u3.FunctionCode=@FunctionCode)
   AND NOT (NULLIF(LTRIM(RTRIM(u3.FunctionCode)),N'') IS NULL AND u3.ScopeType='SITE')));
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_HasDataScope',N'FN') IS NULL EXEC(N'CREATE FUNCTION MES.fn_FVN_Stocktake_HasDataScope(@UserId bigint,@FunctionCode varchar(100),@ScopeType varchar(20),@ScopeValue nvarchar(100),@SiteCode nvarchar(30)) RETURNS bit AS BEGIN RETURN 0; END;');
GO
ALTER FUNCTION MES.fn_FVN_Stocktake_HasDataScope
 (@UserId bigint,@FunctionCode varchar(100),@ScopeType varchar(20),@ScopeValue nvarchar(100),@SiteCode nvarchar(30))
RETURNS bit
AS
BEGIN
 -- Port of UserSession.HasDataScope. Keep the two in step.
 DECLARE @Child bit=CASE WHEN @ScopeType IN('AREA','DEPARTMENT','WAREHOUSE','LINE','PROCESS') THEN 1 ELSE 0 END;
 IF NOT EXISTS(SELECT 1 FROM MES.fn_FVN_Stocktake_EffectiveScope(@UserId,@FunctionCode)) RETURN 0;
 IF @Child=1 AND EXISTS(SELECT 1 FROM MES.fn_FVN_Stocktake_EffectiveScope(@UserId,@FunctionCode) p
   WHERE p.IsAllowed=0 AND p.ScopeType='SITE' AND (p.ScopeValue=N'*' OR p.ScopeValue=@SiteCode)
    AND (NULLIF(LTRIM(RTRIM(p.SiteCode)),N'') IS NULL OR p.SiteCode=@SiteCode))
  RETURN 0;
 IF EXISTS(SELECT 1 FROM MES.fn_FVN_Stocktake_EffectiveScope(@UserId,@FunctionCode) p
   WHERE p.IsAllowed=0 AND (p.ScopeType='ALL' OR (p.ScopeType=@ScopeType AND (p.ScopeValue=N'*' OR p.ScopeValue=@ScopeValue)))
    AND (NULLIF(LTRIM(RTRIM(p.SiteCode)),N'') IS NULL OR p.SiteCode=@SiteCode))
  RETURN 0;
 IF EXISTS(SELECT 1 FROM MES.fn_FVN_Stocktake_EffectiveScope(@UserId,@FunctionCode) p
   WHERE p.IsAllowed=1 AND (p.ScopeType='ALL' OR (p.ScopeType=@ScopeType AND (p.ScopeValue=N'*' OR p.ScopeValue=@ScopeValue)))
    AND (NULLIF(LTRIM(RTRIM(p.SiteCode)),N'') IS NULL OR p.SiteCode=@SiteCode))
  RETURN 1;
 IF @Child=0 RETURN 0;
 -- No direct row: a SITE allow covers child dimensions unless the policy narrows that dimension with its own allow-list.
 IF NOT EXISTS(SELECT 1 FROM MES.fn_FVN_Stocktake_EffectiveScope(@UserId,@FunctionCode) p
   WHERE p.IsAllowed=1 AND (p.ScopeType='ALL' OR (p.ScopeType='SITE' AND (p.ScopeValue=N'*' OR p.ScopeValue=@SiteCode)))
    AND (NULLIF(LTRIM(RTRIM(p.SiteCode)),N'') IS NULL OR p.SiteCode=@SiteCode))
  RETURN 0;
 IF EXISTS(SELECT 1 FROM MES.fn_FVN_Stocktake_EffectiveScope(@UserId,@FunctionCode) p
   WHERE p.IsAllowed=1 AND p.ScopeType=@ScopeType AND (NULLIF(LTRIM(RTRIM(p.SiteCode)),N'') IS NULL OR p.SiteCode=@SiteCode))
  RETURN 0;
 RETURN 1;
END;
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_HasPermission',N'FN') IS NULL EXEC(N'CREATE FUNCTION MES.fn_FVN_Stocktake_HasPermission(@UserId bigint,@FunctionCode varchar(100),@ActionCode varchar(20)) RETURNS bit AS BEGIN RETURN 0; END;');
GO
ALTER FUNCTION MES.fn_FVN_Stocktake_HasPermission(@UserId bigint,@FunctionCode varchar(100),@ActionCode varchar(20))
RETURNS bit
AS
BEGIN
 -- Same rule as SEC.usp_Account_GetAccessProfile: user override first, else the most restrictive role grant; no grant = denied.
 DECLARE @Effect varchar(5),@Min int;
 IF NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog WHERE FunctionCode=@FunctionCode AND IsActive=1) RETURN 0;
 IF NOT EXISTS(SELECT 1 FROM SEC.ActionCatalog WHERE ActionCode=@ActionCode) RETURN 0;
 SELECT @Effect=Effect FROM SEC.UserFunctionOverride WHERE UserId=@UserId AND FunctionCode=@FunctionCode AND ActionCode=@ActionCode;
 IF @Effect='DENY' RETURN 0;
 IF @Effect='ALLOW' RETURN 1;
 SELECT @Min=MIN(CONVERT(int,p.IsAllowed))
 FROM SEC.UserRole ur
 JOIN SEC.Role r ON r.RoleId=ur.RoleId AND r.IsActive=1
 JOIN SEC.RoleFunctionPermission p ON p.RoleId=r.RoleId
 WHERE ur.UserId=@UserId AND p.FunctionCode=@FunctionCode AND p.ActionCode=@ActionCode;
 RETURN CASE WHEN ISNULL(@Min,0)=1 THEN 1 ELSE 0 END;
END;
GO
IF OBJECT_ID(N'MES.fn_FVN_Stocktake_ResolveActor',N'FN') IS NULL EXEC(N'CREATE FUNCTION MES.fn_FVN_Stocktake_ResolveActor(@ActorCode nvarchar(100)) RETURNS bigint AS BEGIN RETURN NULL; END;');
GO
ALTER FUNCTION MES.fn_FVN_Stocktake_ResolveActor(@ActorCode nvarchar(100))
RETURNS bigint
AS
BEGIN
 -- The application sends ActorCode = EmployeeCode when present, otherwise UserName (UserSession.ActorCode).
 -- NULL = no active account; 0 = ambiguous (several accounts share the code).
 DECLARE @Code nvarchar(100)=LTRIM(RTRIM(ISNULL(@ActorCode,N''))),@N int,@Id bigint;
 IF @Code=N'' RETURN NULL;
 SELECT @N=COUNT(*),@Id=MIN(UserId)
 FROM SEC.UserAccount
 WHERE IsActive=1
  AND ((NULLIF(LTRIM(RTRIM(EmployeeCode)),N'') IS NOT NULL AND LTRIM(RTRIM(EmployeeCode))=@Code)
    OR (NULLIF(LTRIM(RTRIM(EmployeeCode)),N'') IS NULL AND UserNameNormalized=UPPER(@Code)));
 RETURN CASE WHEN @N=1 THEN @Id WHEN @N>1 THEN CAST(0 AS bigint) ELSE NULL END;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_DemandAccess',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_DemandAccess AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_DemandAccess
 @ActorCode nvarchar(100),@FunctionCode varchar(100),@ActionCode varchar(20),@SiteCode nvarchar(30),
 @AreaCode varchar(8)=NULL,@WarehouseId int=NULL
AS
BEGIN
 SET NOCOUNT ON;
 -- Permission is read from @FunctionCode; the data scope (Area / Warehouse / Site) is always the one of WAREHOUSE.STOCK_ADJUST,
 -- exactly as the form checks it, so the new functions need no scope rows of their own.
 DECLARE @Enforce bit,@UserId bigint,@Scope varchar(100)='WAREHOUSE.STOCK_ADJUST',@Msg nvarchar(400),@HasWarehousePolicy bit;
 SELECT @Enforce=p.EnforceSqlPermission FROM MES.fn_FVN_StocktakePolicy(@SiteCode,ISNULL(@AreaCode,'*')) p;
 IF @Enforce=0 RETURN;
 SET @UserId=MES.fn_FVN_Stocktake_ResolveActor(@ActorCode);
 IF @UserId IS NULL THROW 58540,N'Không tìm thấy tài khoản đang hoạt động ứng với ActorCode; từ chối thao tác kiểm kê.',1;
 IF @UserId=0 THROW 58542,N'ActorCode khớp nhiều tài khoản; từ chối thao tác kiểm kê.',1;
 IF MES.fn_FVN_Stocktake_HasPermission(@UserId,@FunctionCode,'VIEW')=0 OR MES.fn_FVN_Stocktake_HasPermission(@UserId,@FunctionCode,@ActionCode)=0
 BEGIN
  SET @Msg=N'Tài khoản không có quyền '+@ActionCode+N' tại chức năng '+@FunctionCode+N'.';
  THROW 58541,@Msg,1;
 END;
 IF @AreaCode IS NULL
 BEGIN
  IF MES.fn_FVN_Stocktake_HasDataScope(@UserId,@Scope,'SITE',@SiteCode,@SiteCode)=0
   THROW 58543,N'Ngoài phạm vi dữ liệu được cấp (Site).',1;
  RETURN;
 END;
 IF MES.fn_FVN_Stocktake_HasDataScope(@UserId,@Scope,'AREA',@AreaCode,@SiteCode)=0
 BEGIN
  SET @Msg=N'Ngoài phạm vi dữ liệu được cấp (Area '+@AreaCode+N').';
  THROW 58543,@Msg,1;
 END;
 -- Same quirk as the form: a warehouse policy exists when the account has WAREHOUSE scope rows for WAREHOUSE.STOCK_VIEW.
 SET @HasWarehousePolicy=CASE WHEN
  EXISTS(SELECT 1 FROM SEC.UserDataScope s WHERE s.UserId=@UserId AND s.FunctionCode='WAREHOUSE.STOCK_VIEW' AND s.ScopeType='WAREHOUSE')
  OR EXISTS(SELECT 1 FROM SEC.UserRole ur JOIN SEC.Role r ON r.RoleId=ur.RoleId AND r.IsActive=1
            JOIN SEC.RoleDataScope s ON s.RoleId=r.RoleId
            WHERE ur.UserId=@UserId AND s.FunctionCode='WAREHOUSE.STOCK_VIEW' AND s.ScopeType='WAREHOUSE')
  THEN 1 ELSE 0 END;
 IF @HasWarehousePolicy=1
 BEGIN
  IF @WarehouseId IS NULL THROW 58544,N'Đợt kiểm kê toàn Area không thuộc phạm vi kho được cấp cho tài khoản này.',1;
  IF MES.fn_FVN_Stocktake_HasDataScope(@UserId,@Scope,'WAREHOUSE',CONVERT(nvarchar(100),@WarehouseId),@SiteCode)=0
   THROW 58543,N'Ngoài phạm vi dữ liệu được cấp (Kho).',1;
 END;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_DemandAccessById',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_DemandAccessById AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_DemandAccessById
 @StocktakeId bigint,@ActorCode nvarchar(100),@FunctionCode varchar(100),@ActionCode varchar(20)
AS
BEGIN
 SET NOCOUNT ON;
 DECLARE @Site nvarchar(30),@Area varchar(8),@Warehouse int;
 SELECT @Site=SiteCode,@Area=AreaCode,@Warehouse=WarehouseId FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId;
 IF @Site IS NULL THROW 58506,N'Đợt kiểm kê không tồn tại.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccess @ActorCode,@FunctionCode,@ActionCode,@Site,@Area,@Warehouse;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_RequireFreeze',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_RequireFreeze AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId bigint,@LockForPost bit=0
AS
BEGIN
 SET NOCOUNT ON;
 -- Call inside the caller's transaction. The freeze row stays locked until that transaction ends, so Unfreeze cannot run in between.
 -- @LockForPost=1 (approve/post) takes an update lock; counting takes a shared lock so counters do not serialize on each other.
 DECLARE @Site nvarchar(30),@Area varchar(8),@Require bit,@Found bigint;
 SELECT @Site=SiteCode,@Area=AreaCode FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId;
 IF @Site IS NULL THROW 58506,N'Đợt kiểm kê không tồn tại.',1;
 SELECT @Require=p.RequireFreeze FROM MES.fn_FVN_StocktakePolicy(@Site,@Area) p;
 IF @Require=0 RETURN;
 IF @LockForPost=1
  SELECT @Found=FreezeId FROM MES.FVN_StocktakeFreeze WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL;
 ELSE
  SELECT @Found=FreezeId FROM MES.FVN_StocktakeFreeze WITH(HOLDLOCK) WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL;
 IF @Found IS NULL
  THROW 58504,N'Chưa đóng kho (khoá giao dịch) cho đợt kiểm kê này. Dùng "Đóng kho" trước khi đếm / duyệt.',1;
END;
GO
/* ---------- 4. Variance control views ---------- */
IF OBJECT_ID(N'MES.vw_FVN_StocktakeLineControl',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_StocktakeLineControl AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_StocktakeLineControl
AS
SELECT l.StocktakeId,l.StocktakeLineId,f.EffPass AS EffCountPass,
 CASE WHEN l.CountedQty IS NULL THEN CAST(NULL AS decimal(19,4))
      WHEN l.ExpectedQty=0 THEN CASE WHEN l.CountedQty=0 THEN CAST(0 AS decimal(19,4)) ELSE CAST(100 AS decimal(19,4)) END
      ELSE CAST(ABS(l.VarianceQty)*100/l.ExpectedQty AS decimal(19,4)) END AS VariancePct,
 CAST(f.Exceeds AS bit) AS ExceedsRecountThreshold,
 -- Recount is owed only after the FIRST count exceeded the threshold; the second count is final.
 CAST(CASE WHEN f.Exceeds=1 AND f.EffPass=1 AND l.InventoryTransactionId IS NULL THEN 1 ELSE 0 END AS bit) AS RecountRequired,
 CAST(f.ReasonReq AS bit) AS ReasonRequired,
 CAST(CASE WHEN f.ReasonReq=1 AND NULLIF(LTRIM(RTRIM(l.VarianceReason)),N'') IS NULL AND l.InventoryTransactionId IS NULL THEN 1 ELSE 0 END AS bit) AS ReasonMissing
FROM MES.FVN_StocktakeLine l
JOIN MES.FVN_StocktakeHeader h ON h.StocktakeId=l.StocktakeId
CROSS APPLY MES.fn_FVN_StocktakePolicy(h.SiteCode,h.AreaCode) p
CROSS APPLY
(
 SELECT
  CASE WHEN l.CountedQty IS NULL THEN 0 WHEN l.CountPass=0 THEN 1 ELSE CONVERT(int,l.CountPass) END AS EffPass,
  CASE WHEN l.CountedQty IS NULL OR l.VarianceQty=0 THEN 0
       WHEN l.ExpectedQty=0 THEN 1
       WHEN ABS(l.VarianceQty)*100>p.RecountThresholdPct*l.ExpectedQty THEN 1
       WHEN p.RecountThresholdQty IS NOT NULL AND ABS(l.VarianceQty)>=p.RecountThresholdQty THEN 1
       ELSE 0 END AS Exceeds,
  CASE WHEN l.CountedQty IS NULL OR l.VarianceQty=0 THEN 0
       WHEN l.ExpectedQty=0 THEN 1
       WHEN ABS(l.VarianceQty)*100>p.ReasonRequiredAbovePct*l.ExpectedQty THEN 1
       ELSE 0 END AS ReasonReq
) f;
GO
IF OBJECT_ID(N'MES.vw_FVN_StocktakeSummary',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_StocktakeSummary AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_StocktakeSummary
AS
SELECT h.StocktakeId,h.SiteCode,h.StocktakeNo,h.AreaCode,h.WarehouseId,w.Name AS WarehouseName,
 h.Status,h.SnapshotAtUtc,h.CreatedAtUtc,h.CreatedBy,h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc,
 COUNT(l.StocktakeLineId) AS LineCount,
 SUM(CASE WHEN l.CountedQty IS NOT NULL THEN 1 ELSE 0 END) AS CountedLineCount,
 SUM(CASE WHEN l.StocktakeLineId IS NOT NULL AND l.CountedQty IS NULL THEN 1 ELSE 0 END) AS PendingLineCount,
 SUM(CASE WHEN l.CountedQty IS NOT NULL AND l.VarianceQty<>0 THEN 1 ELSE 0 END) AS VarianceLineCount,
 CAST(CASE WHEN fz.FreezeId IS NULL THEN 0 ELSE 1 END AS bit) AS IsFrozen,
 fz.FrozenAtUtc,fz.FrozenBy,
 SUM(CASE WHEN c.RecountRequired=1 THEN 1 ELSE 0 END) AS RecountRequiredLineCount,
 SUM(CASE WHEN c.ReasonMissing=1 THEN 1 ELSE 0 END) AS ReasonMissingLineCount
FROM MES.FVN_StocktakeHeader h
LEFT JOIN dbo.FVN_Warehouse w ON w.SiteCode=h.SiteCode AND w.WarehouseId=h.WarehouseId
LEFT JOIN MES.FVN_StocktakeLine l ON l.StocktakeId=h.StocktakeId
LEFT JOIN MES.vw_FVN_StocktakeLineControl c ON c.StocktakeLineId=l.StocktakeLineId
LEFT JOIN MES.FVN_StocktakeFreeze fz ON fz.StocktakeId=h.StocktakeId AND fz.UnfrozenAtUtc IS NULL
GROUP BY h.StocktakeId,h.SiteCode,h.StocktakeNo,h.AreaCode,h.WarehouseId,w.Name,h.Status,h.SnapshotAtUtc,h.CreatedAtUtc,h.CreatedBy,
 h.SubmittedAtUtc,h.SubmittedBy,h.ApprovedAtUtc,h.ApprovedBy,h.PostedAtUtc,fz.FreezeId,fz.FrozenAtUtc,fz.FrozenBy;
GO
IF OBJECT_ID(N'MES.vw_FVN_StocktakeFrozenLocation',N'V') IS NULL EXEC(N'CREATE VIEW MES.vw_FVN_StocktakeFrozenLocation AS SELECT 1 AS X;');
GO
ALTER VIEW MES.vw_FVN_StocktakeFrozenLocation
AS
-- Locations covered by an ACTIVE freeze: same Slot -> primary MES Location resolution the stocktake itself uses (204 Create / 205 Rebase).
SELECT DISTINCT f.StocktakeId,f.SiteCode,sm.LocationNo
FROM MES.FVN_StocktakeFreeze f
JOIN dbo.FVN_SlotMesLocation sm ON sm.SiteCode=f.SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
WHERE f.UnfrozenAtUtc IS NULL
 AND w.AreaCode=f.AreaCode AND (f.AreaCode='FG' OR a.AreaCode=f.AreaCode)
 AND (f.WarehouseId IS NULL OR w.WarehouseId=f.WarehouseId);
GO
/* ---------- 5. Ledger fence ---------- */
IF OBJECT_ID(N'MES.TR_FVN_InventoryTransaction_StocktakeFreeze',N'TR') IS NOT NULL DROP TRIGGER MES.TR_FVN_InventoryTransaction_StocktakeFreeze;
GO
EXEC(N'
CREATE TRIGGER MES.TR_FVN_InventoryTransaction_StocktakeFreeze ON MES.FVN_InventoryTransaction AFTER INSERT
AS
BEGIN
 SET NOCOUNT ON;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeFreeze WHERE UnfrozenAtUtc IS NULL) RETURN;
 -- The only movements allowed into a frozen Location are the adjustments of the very stocktake that froze it, and only
 -- while ApproveAndPost is running (header APPROVED inside its transaction; other sessions see POSTED once it commits).
 IF EXISTS(SELECT 1 FROM inserted i
           JOIN MES.vw_FVN_StocktakeFrozenLocation z ON z.SiteCode=i.SiteCode AND (z.LocationNo=i.FromLocationNo OR z.LocationNo=i.ToLocationNo)
           WHERE NOT (i.ReferenceType=''STOCKTAKE'' AND EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader h
                       WHERE h.StocktakeId=z.StocktakeId AND h.StocktakeNo=i.ReferenceNo AND h.Status=''APPROVED'')))
  THROW 58500,N''Kho đang đóng để kiểm kê: không ghi được giao dịch tồn tại Location này cho đến khi mở kho (MES.usp_FVN_Stocktake_Unfreeze).'',1;
END');
GO
/* ---------- 6. Count core (shared by SetCount / ImportCounts / ConfirmMatch) ---------- */
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ApplyCounts',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ApplyCounts AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ApplyCounts
 @StocktakeId bigint,@ActorCode nvarchar(100),@EventType varchar(20),@Reason nvarchar(1000)=NULL,@Applied int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON;
 -- Caller owns the transaction and creates:
 --   #CountInput(StocktakeLineId bigint PRIMARY KEY, Qty decimal(19,6) NOT NULL, Note nvarchar(1000) NULL)
 --   #CountRejected(StocktakeLineId bigint NOT NULL, ErrorCode int NOT NULL, Message nvarchar(400) NOT NULL)
 -- Two-pass rule: the first count that exceeds the policy threshold must be repeated, by another person when the policy says so.
 DECLARE @Site nvarchar(30),@Area varchar(8),@DiffPerson bit;
 SELECT @Site=SiteCode,@Area=AreaCode FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId;
 SELECT @DiffPerson=p.RecountByDifferentPerson FROM MES.fn_FVN_StocktakePolicy(@Site,@Area) p;
 CREATE TABLE #Apply(StocktakeLineId bigint NOT NULL PRIMARY KEY,Qty decimal(19,6) NOT NULL,PrevQty decimal(19,6) NULL,PrevBy nvarchar(100) NULL,
  PrevPass int NOT NULL,NeedsRecount bit NOT NULL,NewPass tinyint NOT NULL,Note nvarchar(1000) NULL);
 INSERT #Apply(StocktakeLineId,Qty,PrevQty,PrevBy,PrevPass,NeedsRecount,NewPass,Note)
 SELECT i.StocktakeLineId,i.Qty,l.CountedQty,l.CountedBy,c.EffCountPass,c.RecountRequired,0,i.Note
 FROM #CountInput i
 JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=i.StocktakeLineId AND l.StocktakeId=@StocktakeId
 JOIN MES.vw_FVN_StocktakeLineControl c ON c.StocktakeLineId=l.StocktakeLineId;

 INSERT #CountRejected(StocktakeLineId,ErrorCode,Message)
 SELECT a.StocktakeLineId,58511,N'Dòng này phải đếm lại và người đếm lại phải khác người đếm lần đầu.'
 FROM #Apply a WHERE a.NeedsRecount=1 AND @DiffPerson=1 AND a.PrevBy=@ActorCode;
 DELETE a FROM #Apply a WHERE EXISTS(SELECT 1 FROM #CountRejected r WHERE r.StocktakeLineId=a.StocktakeLineId);

 UPDATE #Apply SET NewPass=CASE WHEN NeedsRecount=1 THEN 2 WHEN PrevPass>=2 THEN PrevPass ELSE 1 END;

 UPDATE l SET CountedQty=a.Qty,CountedBy=@ActorCode,CountedAtUtc=SYSUTCDATETIME(),CountPass=a.NewPass,
  FirstCountedQty=CASE WHEN a.NewPass=1 THEN a.Qty ELSE ISNULL(l.FirstCountedQty,a.PrevQty) END,
  FirstCountedBy=CASE WHEN a.NewPass=1 THEN @ActorCode ELSE ISNULL(l.FirstCountedBy,a.PrevBy) END,
  -- A reason belongs to a specific count: drop it when the counted quantity changes.
  VarianceReason=CASE WHEN a.PrevQty IS NOT NULL AND a.PrevQty=a.Qty THEN l.VarianceReason ELSE NULL END,
  VarianceReasonBy=CASE WHEN a.PrevQty IS NOT NULL AND a.PrevQty=a.Qty THEN l.VarianceReasonBy ELSE NULL END,
  VarianceReasonAtUtc=CASE WHEN a.PrevQty IS NOT NULL AND a.PrevQty=a.Qty THEN l.VarianceReasonAtUtc ELSE NULL END
 FROM MES.FVN_StocktakeLine l JOIN #Apply a ON a.StocktakeLineId=l.StocktakeLineId;
 SET @Applied=@@ROWCOUNT;

 INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
 SELECT @StocktakeId,a.StocktakeLineId,@EventType,@ActorCode,a.PrevQty,a.Qty,
  LEFT(CASE WHEN a.NeedsRecount=1 THEN N'[RECOUNT] ' ELSE N'' END+ISNULL(NULLIF(a.Note,N''),ISNULL(@Reason,N'')),1000)
 FROM #Apply a;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_SetCount
 @StocktakeId bigint,@StocktakeLineId bigint,@CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 IF @CountedQty<0 OR @CountedQty IS NULL THROW 58420,N'Số lượng kiểm đếm phải >= 0.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58421,N'ActorCode là bắt buộc.',1;
 SET @ActorCode=LTRIM(RTRIM(@ActorCode));
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 DECLARE @Applied int=0,@Msg nvarchar(400);
 CREATE TABLE #CountInput(StocktakeLineId bigint NOT NULL PRIMARY KEY,Qty decimal(19,6) NOT NULL,Note nvarchar(1000) NULL);
 CREATE TABLE #CountRejected(StocktakeLineId bigint NOT NULL,ErrorCode int NOT NULL,Message nvarchar(400) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
   THROW 58422,N'Đợt kiểm kê không ở trạng thái COUNTING.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND StocktakeLineId=@StocktakeLineId AND InventoryTransactionId IS NULL)
   THROW 58423,N'Dòng kiểm kê không tồn tại hoặc đã được ghi sổ.',1;
  INSERT #CountInput(StocktakeLineId,Qty,Note) VALUES(@StocktakeLineId,@CountedQty,NULL);
  EXEC MES.usp_FVN_Stocktake_ApplyCounts @StocktakeId,@ActorCode,'COUNTED',@Reason,@Applied OUTPUT;
  SELECT TOP (1) @Msg=Message FROM #CountRejected;
  IF @Msg IS NOT NULL THROW 58511,@Msg,1;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Submit
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 -- Action stays EDIT (not CONFIRM) so existing roles keep working.
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 DECLARE @DriftCount int,@RecountCount int,@Msg nvarchar(400);
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
   THROW 58430,N'Đợt kiểm kê không ở trạng thái COUNTING.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
   THROW 58431,N'Còn dòng chưa kiểm đếm.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  SELECT @RecountCount=COUNT(*) FROM MES.vw_FVN_StocktakeLineControl WHERE StocktakeId=@StocktakeId AND RecountRequired=1;
  IF @RecountCount>0
  BEGIN
   SET @Msg=N'Còn '+CONVERT(nvarchar(20),@RecountCount)+N' dòng phải đếm lại (lệch vượt ngưỡng chính sách). Người khác đếm lại các dòng này trước khi nộp.';
   THROW 58510,@Msg,1;
  END;
  SELECT @DriftCount=COUNT(*) FROM MES.vw_FVN_StocktakeLineDrift WHERE StocktakeId=@StocktakeId AND DriftQty<>0;
  IF @DriftCount>0
  BEGIN
   SET @Msg=N'Tồn MES đã thay đổi so với snapshot ở '+CONVERT(nvarchar(20),@DriftCount)+N' dòng. Bấm "Đồng bộ lại tồn" rồi đếm lại các dòng đó trước khi nộp.';
   THROW 58432,@Msg,1;
  END;
  UPDATE MES.FVN_StocktakeHeader SET Status='SUBMITTED',SubmittedAtUtc=SYSUTCDATETIME(),SubmittedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,'SUBMITTED',@ActorCode);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ApproveAndPost
 @StocktakeId bigint,@ActorCode nvarchar(100)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58450,N'ActorCode là bắt buộc.',1;
 DECLARE @Site nvarchar(30),@No nvarchar(80),@Status varchar(16),@Txn bigint,@LineId bigint,@Delta decimal(19,6),
  @Part nvarchar(100),@LotId bigint,@Slot int,@State varchar(16),@Qty decimal(19,6),@LineNo int,@Type varchar(20),
  @Idem nvarchar(180),@FromSlot int,@ToSlot int,@FromState varchar(16),@ToState varchar(16);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Site=SiteCode,@No=StocktakeNo,@Status=Status FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Site IS NULL THROW 58451,N'Đợt kiểm kê không tồn tại.',1;
  IF @Status<>'SUBMITTED' THROW 58452,N'Đợt kiểm kê phải ở trạng thái SUBMITTED.',1;
  -- Four-eyes: the approver must not have created, counted (at any time, not only the last CountedBy), added lines to, or submitted this stocktake.
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedBy=@ActorCode)
   OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN('COUNTED','LINE_ADDED','CONFIRMED_MATCH','IMPORTED') AND ActorCode=@ActorCode)
   THROW 58453,N'Người duyệt phải khác người đã kiểm đếm (four-eyes).',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (CreatedBy=@ActorCode OR SubmittedBy=@ActorCode))
   THROW 58456,N'Người duyệt phải khác người tạo và người nộp đợt kiểm kê.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedQty IS NULL)
   THROW 58454,N'Còn dòng chưa kiểm đếm.',1;
  -- Policy gates (206). The freeze row is locked here until commit: no ledger movement can slip in between the drift check and the posting,
  -- and Unfreeze cannot run meanwhile. With RequireFreeze=0 in the policy this lock is skipped and the old drift-only protection remains.
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,1;
  DECLARE @RecountCount int,@ReasonMissing int,@PolicyMsg nvarchar(400);
  SELECT @RecountCount=SUM(CASE WHEN RecountRequired=1 THEN 1 ELSE 0 END),@ReasonMissing=SUM(CASE WHEN ReasonMissing=1 THEN 1 ELSE 0 END)
  FROM MES.vw_FVN_StocktakeLineControl WHERE StocktakeId=@StocktakeId;
  IF ISNULL(@RecountCount,0)>0
  BEGIN
   SET @PolicyMsg=N'Còn '+CONVERT(nvarchar(20),@RecountCount)+N' dòng phải đếm lại (lệch vượt ngưỡng). Từ chối / mở lại đợt để đếm lại.';
   THROW 58510,@PolicyMsg,1;
  END;
  IF ISNULL(@ReasonMissing,0)>0
  BEGIN
   SET @PolicyMsg=N'Còn '+CONVERT(nvarchar(20),@ReasonMissing)+N' dòng lệch chưa có lý do. Ghi lý do chênh lệch trước khi duyệt.';
   THROW 58520,@PolicyMsg,1;
  END;
  -- The adjustment is Counted-Expected, so it is only valid while the ledger still equals the snapshot (Expected).
  -- If stock moved after the snapshot, refuse to post; the stocktake must be rejected/reopened, rebased and recounted.
  DECLARE @DriftCount int,@DriftMsg nvarchar(400);
  SELECT @DriftCount=COUNT(*) FROM MES.vw_FVN_StocktakeLineDrift WHERE StocktakeId=@StocktakeId AND DriftQty<>0;
  IF @DriftCount>0
  BEGIN
   SET @DriftMsg=N'Tồn MES đã thay đổi so với snapshot ở '+CONVERT(nvarchar(20),@DriftCount)+N' dòng. Từ chối/mở lại đợt, bấm "Đồng bộ lại tồn" rồi đếm lại.';
   THROW 58457,@DriftMsg,1;
  END;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine l JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
            WHERE l.StocktakeId=@StocktakeId AND l.CountedQty<d.CurrentReservedQty)
   THROW 58455,N'Số đếm thấp hơn lượng đã reserve hiện tại. Phải xử lý reservation trước khi điều chỉnh giảm.',1;
  UPDATE MES.FVN_StocktakeHeader SET Status='APPROVED',ApprovedAtUtc=SYSUTCDATETIME(),ApprovedBy=@ActorCode WHERE StocktakeId=@StocktakeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode) VALUES(@StocktakeId,'APPROVED',@ActorCode);

  DECLARE cur CURSOR LOCAL FAST_FORWARD FOR
   SELECT StocktakeLineId,PartNo,MaterialLotId,PostingSlotId,StockState,VarianceQty
   FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND VarianceQty<>0 ORDER BY StocktakeLineId;
  OPEN cur;
  FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  WHILE @@FETCH_STATUS=0
  BEGIN
   SET @Qty=ABS(@Delta); SET @Txn=NULL;
   SET @Type=CASE WHEN @Delta>0 THEN 'ADJUST_IN' ELSE 'ADJUST_OUT' END;
   SET @LineNo=CONVERT(int,@LineId % 2147483647);
   SET @Idem=N'STOCKTAKE:'+@Site+N':'+CONVERT(nvarchar(20),@StocktakeId)+N':'+CONVERT(nvarchar(20),@LineId);
   -- T-SQL does not allow expressions (CASE) as EXEC arguments; resolve them into variables first.
   SET @FromSlot=CASE WHEN @Delta<0 THEN @Slot ELSE NULL END;
   SET @ToSlot=CASE WHEN @Delta>0 THEN @Slot ELSE NULL END;
   SET @FromState=CASE WHEN @Delta<0 THEN @State ELSE NULL END;
   SET @ToState=CASE WHEN @Delta>0 THEN @State ELSE NULL END;
   EXEC dbo.usp_FVN_PCTP_PostStockMovement
    @SiteCode=@Site,@PartNo=@Part,@MaterialLotId=@LotId,@MovementType=@Type,@Quantity=@Qty,
    @ReferenceType='STOCKTAKE',@IdempotencyKey=@Idem,
    @ActorCode=@ActorCode,@InventoryTransactionId=@Txn OUTPUT,
    @FromSlotId=@FromSlot,
    @ToSlotId=@ToSlot,
    @FromStockState=@FromState,
    @ToStockState=@ToState,
    @ReferenceNo=@No,@ReferenceLineNo=@LineNo,@TransactionAtUtc=NULL;
   UPDATE MES.FVN_StocktakeLine SET InventoryTransactionId=@Txn WHERE StocktakeLineId=@LineId;
   INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason,InventoryTransactionId)
   VALUES(@StocktakeId,@LineId,'POSTED',@ActorCode,N'Approved stocktake variance '+CONVERT(nvarchar(60),@Delta),@Txn);
   FETCH NEXT FROM cur INTO @LineId,@Part,@LotId,@Slot,@State,@Delta;
  END;
  CLOSE cur; DEALLOCATE cur;
  UPDATE MES.FVN_StocktakeHeader SET Status='POSTED',PostedAtUtc=SYSUTCDATETIME() WHERE StocktakeId=@StocktakeId;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF CURSOR_STATUS('local','cur')>=0 CLOSE cur;
  IF CURSOR_STATUS('local','cur')>-3 DEALLOCATE cur;
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Create
 @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int=NULL,@ActorCode nvarchar(100),@StocktakeId bigint OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @AreaCode=UPPER(LTRIM(RTRIM(ISNULL(@AreaCode,''))));
 IF @SiteCode=N'' OR @ActorCode IS NULL OR LTRIM(RTRIM(@ActorCode))=N'' THROW 58410,N'SiteCode và ActorCode là bắt buộc.',1;
 IF @AreaCode NOT IN('PART','WIP','FG') THROW 58411,N'AreaCode chỉ nhận PART, WIP hoặc FG.',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1) THROW 58412,N'Site không hoạt động.',1;
 IF @WarehouseId IS NOT NULL AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND WarehouseId=@WarehouseId AND IsActive=1 AND AreaCode=@AreaCode)
  THROW 58413,N'Kho không hoạt động hoặc không thuộc Area đã chọn.',1;
 IF @AreaCode IN('PART','WIP') AND NOT EXISTS(SELECT 1 FROM dbo.FVN_InventoryAreaSlot WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode AND IsActive=1)
  THROW 58414,N'Area chưa có Slot vật lý được gán; không thể tạo đợt kiểm kê.',1;
 IF @AreaCode='FG' AND NOT EXISTS(SELECT 1 FROM dbo.FVN_Warehouse WHERE SiteCode=@SiteCode AND AreaCode='FG' AND IsActive=1)
  THROW 58416,N'Site chưa có Warehouse FG hoạt động.',1;

 EXEC MES.usp_FVN_Stocktake_DemandAccess @ActorCode,'WAREHOUSE.STOCK_ADJUST','CREATE',@SiteCode,@AreaCode,@WarehouseId;
 BEGIN TRY
  BEGIN TRANSACTION;
  -- Serialize creation per Site/Area so two sessions cannot both pass the open-stocktake check.
  DECLARE @LockRes nvarchar(255)=N'STOCKTAKE:'+@SiteCode+N':'+@AreaCode,@LockRc int;
  EXEC @LockRc=sp_getapplock @Resource=@LockRes,@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
  IF @LockRc<0 THROW 58417,N'Không khoá được Area để tạo đợt kiểm kê, thử lại sau.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader h
   WHERE h.SiteCode=@SiteCode AND h.AreaCode=@AreaCode AND h.Status IN('COUNTING','SUBMITTED','REJECTED','APPROVED')
    AND (@WarehouseId IS NULL OR h.WarehouseId IS NULL OR h.WarehouseId=@WarehouseId))
   THROW 58418,N'Đã có đợt kiểm kê đang mở cho Area/Kho này. Hoàn tất hoặc huỷ trước khi tạo đợt mới.',1;
  DECLARE @Now datetime2(3)=SYSUTCDATETIME(),@No nvarchar(80);
  INSERT MES.FVN_StocktakeHeader(SiteCode,StocktakeNo,AreaCode,WarehouseId,Status,SnapshotAtUtc,CreatedBy)
  VALUES(@SiteCode,N'PENDING',@AreaCode,@WarehouseId,'COUNTING',@Now,LTRIM(RTRIM(@ActorCode)));
  SET @StocktakeId=SCOPE_IDENTITY();
  SET @No=N'KK-'+@SiteCode+N'-'+CONVERT(nvarchar(20),@StocktakeId);
  UPDATE MES.FVN_StocktakeHeader SET StocktakeNo=@No WHERE StocktakeId=@StocktakeId;

  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
  SELECT @StocktakeId,b.SiteCode,b.LocationNo,ls.SlotId,b.PartNo,b.MaterialLotId,ml.LotNo,b.StockState,b.OnHandQty,b.ReservedQty
  FROM MES.FVN_InventoryBalance b
  JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.rn=1
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
  WHERE b.SiteCode=@SiteCode AND (b.OnHandQty<>0 OR b.ReservedQty<>0);

  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId)
   THROW 58415,N'Không có tồn MES tại các Location đã map của Area/Warehouse. A0 ảo không thuộc kiểm kê vật lý.',1;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason)
  VALUES(@StocktakeId,'CREATED',LTRIM(RTRIM(@ActorCode)),N'Snapshot canonical MES inventory; A0 virtual slots excluded.');
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reopen
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58442,N'Lý do mở lại là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='REJECTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58443,N'Chỉ được mở lại đợt REJECTED.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='COUNTING',SubmittedAtUtc=NULL,SubmittedBy=NULL,RejectedAtUtc=NULL,RejectedBy=NULL,RejectionReason=NULL
 WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REOPENED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Cancel
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58460,N'Lý do huỷ là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status IN('COUNTING','REJECTED','SUBMITTED'))
  BEGIN ROLLBACK TRANSACTION; THROW 58461,N'Không thể huỷ đợt đã duyệt/ghi sổ.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='CANCELLED',CancelledAtUtc=SYSUTCDATETIME(),CancelledBy=@ActorCode,CancelReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'CANCELLED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Reject
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58440,N'Lý do từ chối là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58444,N'ActorCode là bắt buộc.',1;
 BEGIN TRANSACTION;
 IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='SUBMITTED')
  BEGIN ROLLBACK TRANSACTION; THROW 58441,N'Chỉ được từ chối đợt đã SUBMITTED.',1; END;
 IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WHERE StocktakeId=@StocktakeId AND (CreatedBy=@ActorCode OR SubmittedBy=@ActorCode))
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND CountedBy=@ActorCode)
  OR EXISTS(SELECT 1 FROM MES.FVN_StocktakeEvent WHERE StocktakeId=@StocktakeId AND EventType IN('COUNTED','LINE_ADDED','CONFIRMED_MATCH','IMPORTED') AND ActorCode=@ActorCode)
  BEGIN ROLLBACK TRANSACTION; THROW 58445,N'Người từ chối phải khác người tạo, người đếm và người nộp đợt kiểm kê.',1; END;
 UPDATE MES.FVN_StocktakeHeader SET Status='REJECTED',RejectedAtUtc=SYSUTCDATETIME(),RejectedBy=@ActorCode,RejectionReason=@Reason WHERE StocktakeId=@StocktakeId;
 INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'REJECTED',@ActorCode,@Reason);
 COMMIT TRANSACTION;
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Rebase
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000),@RebasedLineCount int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58480,N'ActorCode là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58481,N'Lý do đồng bộ lại là bắt buộc.',1;
 DECLARE @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int,@Now datetime2(3)=SYSUTCDATETIME(),@Drifted int,@Added int;
 DECLARE @Drift TABLE(StocktakeLineId bigint NOT NULL PRIMARY KEY,PrevCountedQty decimal(19,6) NULL,NewOnHand decimal(19,6) NOT NULL,NewReserved decimal(19,6) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @SiteCode=SiteCode,@AreaCode=AreaCode,@WarehouseId=WarehouseId
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING';
  IF @SiteCode IS NULL THROW 58482,N'Chỉ đồng bộ lại được đợt đang ở trạng thái COUNTING.',1;

  INSERT @Drift(StocktakeLineId,PrevCountedQty,NewOnHand,NewReserved)
  SELECT d.StocktakeLineId,l.CountedQty,d.CurrentOnHandQty,d.CurrentReservedQty
  FROM MES.vw_FVN_StocktakeLineDrift d
  JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=d.StocktakeLineId
  WHERE d.StocktakeId=@StocktakeId AND (d.DriftQty<>0 OR d.CurrentReservedQty<>d.ReservedQty);
  SET @Drifted=@@ROWCOUNT;

  UPDATE l SET ExpectedQty=x.NewOnHand,ReservedQty=x.NewReserved,CountedQty=NULL,CountedBy=NULL,CountedAtUtc=NULL
  FROM MES.FVN_StocktakeLine l JOIN @Drift x ON x.StocktakeLineId=l.StocktakeLineId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
  SELECT @StocktakeId,x.StocktakeLineId,'REBASED',LTRIM(RTRIM(@ActorCode)),x.PrevCountedQty,NULL,@Reason FROM @Drift x;

  -- Stock that appeared in the counted locations after the snapshot.
  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty)
  SELECT @StocktakeId,b.SiteCode,b.LocationNo,ls.SlotId,b.PartNo,b.MaterialLotId,ml.LotNo,b.StockState,b.OnHandQty,b.ReservedQty
  FROM MES.FVN_InventoryBalance b
  JOIN LocationSlot ls ON ls.SiteCode=b.SiteCode AND ls.LocationNo=b.LocationNo AND ls.rn=1
  JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=b.SiteCode AND ml.PartNo=b.PartNo AND ml.MaterialLotId=b.MaterialLotId
  WHERE b.SiteCode=@SiteCode AND (b.OnHandQty<>0 OR b.ReservedQty<>0)
   AND NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine x WHERE x.StocktakeId=@StocktakeId AND x.LocationNo=b.LocationNo
                  AND x.PartNo=b.PartNo AND x.MaterialLotId=b.MaterialLotId AND x.StockState=b.StockState);
  SET @Added=@@ROWCOUNT;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,Reason)
  SELECT @StocktakeId,l.StocktakeLineId,'REBASED',LTRIM(RTRIM(@ActorCode)),@Reason
  FROM MES.FVN_StocktakeLine l WHERE l.StocktakeId=@StocktakeId AND l.IsUnexpected=0 AND l.CreatedAtUtc>=@Now
   AND NOT EXISTS(SELECT 1 FROM @Drift x WHERE x.StocktakeLineId=l.StocktakeLineId);

  UPDATE MES.FVN_StocktakeHeader SET SnapshotAtUtc=@Now WHERE StocktakeId=@StocktakeId;
  SET @RebasedLineCount=ISNULL(@Drifted,0)+ISNULL(@Added,0);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_AddLine
 @StocktakeId bigint,@LocationNo nvarchar(100),@PartNo nvarchar(100),@LotNo nvarchar(120),@StockState varchar(16),
 @CountedQty decimal(19,6),@ActorCode nvarchar(100),@Reason nvarchar(1000),@StocktakeLineId bigint=NULL OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','EDIT';
 SET @LocationNo=LTRIM(RTRIM(ISNULL(@LocationNo,N'')));
 SET @PartNo=LTRIM(RTRIM(ISNULL(@PartNo,N'')));
 SET @LotNo=LTRIM(RTRIM(ISNULL(@LotNo,N'')));
 SET @StockState=UPPER(LTRIM(RTRIM(ISNULL(@StockState,''))));
 IF NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL THROW 58470,N'ActorCode là bắt buộc.',1;
 IF @LocationNo=N'' OR @PartNo=N'' OR @LotNo=N'' THROW 58471,N'Location, PartNo và LotNo là bắt buộc.',1;
 IF @CountedQty IS NULL OR @CountedQty<0 THROW 58472,N'Số lượng kiểm đếm phải >= 0.',1;
 IF @StockState NOT IN('AVAILABLE','QUARANTINE','WIP','FG','BLOCKED') THROW 58473,N'StockState không hợp lệ.',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58474,N'Dòng ngoài snapshot bắt buộc có lý do / ghi chú.',1;
 DECLARE @SiteCode nvarchar(30),@AreaCode varchar(8),@WarehouseId int,@SlotId int,@LotId bigint,@LotRows int,@OnHand decimal(19,6),@Reserved decimal(19,6);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @SiteCode=SiteCode,@AreaCode=AreaCode,@WarehouseId=WarehouseId
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING';
  IF @SiteCode IS NULL THROW 58475,N'Chỉ thêm dòng khi đợt ở trạng thái COUNTING.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  IF NOT EXISTS(SELECT 1 FROM IFS.FVN_InventoryPart WHERE SiteCode=@SiteCode AND PartNo=@PartNo)
   THROW 58476,N'PartNo không tồn tại trong IFS.FVN_InventoryPart của Site.',1;
  ;WITH LocationSlot AS
  (
   SELECT sm.SiteCode,sm.LocationNo,sm.SlotId,
    ROW_NUMBER() OVER(PARTITION BY sm.SiteCode,sm.LocationNo ORDER BY sm.SlotId) AS rn
   FROM dbo.FVN_SlotMesLocation sm
   JOIN dbo.FVN_Slot s ON s.SiteCode=sm.SiteCode AND s.SlotId=sm.SlotId AND s.IsActive=1
   JOIN dbo.FVN_Rack r ON r.SiteCode=s.SiteCode AND r.RackId=s.RackId AND r.IsActive=1
   JOIN dbo.FVN_Warehouse w ON w.SiteCode=r.SiteCode AND w.WarehouseId=r.WarehouseId AND w.IsActive=1
   LEFT JOIN dbo.FVN_InventoryAreaSlot a ON a.SiteCode=s.SiteCode AND a.SlotId=s.SlotId AND a.IsActive=1
   JOIN MES.FVN_IfsInventoryLocation loc ON loc.SiteCode=sm.SiteCode AND loc.LocationNo=sm.LocationNo AND loc.IsActive=1
   WHERE sm.SiteCode=@SiteCode AND sm.IsPrimary=1 AND sm.IsActive=1
    AND w.AreaCode=@AreaCode AND (@AreaCode='FG' OR a.AreaCode=@AreaCode)
    AND (@WarehouseId IS NULL OR w.WarehouseId=@WarehouseId)
  )
  SELECT @SlotId=ls.SlotId FROM LocationSlot ls WHERE ls.rn=1 AND ls.LocationNo=@LocationNo;
  IF @SlotId IS NULL THROW 58478,N'Location không thuộc phạm vi Area/Kho của đợt kiểm kê (hoặc chưa map Slot).',1;
  SELECT @LotRows=COUNT(*),@LotId=MIN(MaterialLotId) FROM MES.FVN_MaterialLot WHERE SiteCode=@SiteCode AND PartNo=@PartNo AND LotNo=@LotNo;
  IF @LotRows=0 THROW 58479,N'Lot chưa có trong MES (MaterialLot). Phải nhập/tạo lot trước khi ghi nhận hàng thừa.',1;
  IF @LotRows>1 THROW 58483,N'LotNo trùng nhiều MaterialLot cho PartNo này; không thể tự chọn.',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND LocationNo=@LocationNo AND PartNo=@PartNo AND MaterialLotId=@LotId AND StockState=@StockState)
   THROW 58484,N'Dòng đã có trong đợt kiểm kê; dùng "Ghi số đếm" thay vì thêm dòng.',1;
  SELECT @OnHand=ISNULL(SUM(OnHandQty),0),@Reserved=ISNULL(SUM(ReservedQty),0)
  FROM MES.FVN_InventoryBalance WHERE SiteCode=@SiteCode AND LocationNo=@LocationNo AND PartNo=@PartNo AND MaterialLotId=@LotId AND StockState=@StockState;
  IF @CountedQty<@Reserved THROW 58485,N'Số đếm thấp hơn lượng đã reserve hiện tại.',1;
  INSERT MES.FVN_StocktakeLine(StocktakeId,SiteCode,LocationNo,PostingSlotId,PartNo,MaterialLotId,LotNo,StockState,ExpectedQty,ReservedQty,CountedQty,CountedBy,CountedAtUtc,IsUnexpected)
  VALUES(@StocktakeId,@SiteCode,@LocationNo,@SlotId,@PartNo,@LotId,@LotNo,@StockState,@OnHand,@Reserved,@CountedQty,LTRIM(RTRIM(@ActorCode)),SYSUTCDATETIME(),1);
  SET @StocktakeLineId=SCOPE_IDENTITY();
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,PreviousCountedQty,CountedQty,Reason)
  VALUES(@StocktakeId,@StocktakeLineId,'LINE_ADDED',LTRIM(RTRIM(@ActorCode)),NULL,@CountedQty,@Reason);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
/* ---------- 7. Freeze / unfreeze ---------- */
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Freeze',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Freeze AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Freeze @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)=NULL
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @ActorCode=N'' THROW 58507,N'ActorCode là bắt buộc.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCKTAKE_FREEZE','CONFIRM';
 DECLARE @Site nvarchar(30),@Area varchar(8),@Warehouse int,@Status varchar(16);
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Site=SiteCode,@Area=AreaCode,@Warehouse=WarehouseId,@Status=Status
  FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Site IS NULL THROW 58506,N'Đợt kiểm kê không tồn tại.',1;
  IF @Status NOT IN('COUNTING','SUBMITTED','REJECTED') THROW 58501,N'Chỉ đóng kho cho đợt kiểm kê đang mở (COUNTING / SUBMITTED / REJECTED).',1;
  IF EXISTS(SELECT 1 FROM MES.FVN_StocktakeFreeze WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL)
   THROW 58502,N'Kho đã được đóng cho đợt kiểm kê này.',1;
  INSERT MES.FVN_StocktakeFreeze(StocktakeId,SiteCode,AreaCode,WarehouseId,FrozenBy,FreezeReason) VALUES(@StocktakeId,@Site,@Area,@Warehouse,@ActorCode,@Reason);
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason) VALUES(@StocktakeId,'FROZEN',@ActorCode,ISNULL(@Reason,N'Đóng kho để kiểm kê'));
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_Unfreeze',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_Unfreeze AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_Unfreeze @StocktakeId bigint,@ActorCode nvarchar(100),@Reason nvarchar(1000)
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @ActorCode=N'' THROW 58507,N'ActorCode là bắt buộc.',1;
 IF NULLIF(LTRIM(RTRIM(@Reason)),N'') IS NULL THROW 58508,N'Lý do mở kho là bắt buộc.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCKTAKE_FREEZE','CANCEL';
 DECLARE @Status varchar(16),@FreezeId bigint;
 BEGIN TRY
  BEGIN TRANSACTION;
  SELECT @Status=Status FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId;
  IF @Status IS NULL THROW 58506,N'Đợt kiểm kê không tồn tại.',1;
  IF @Status='APPROVED' THROW 58505,N'Đợt đang được duyệt và ghi sổ; chưa mở kho được.',1;
  SELECT @FreezeId=FreezeId FROM MES.FVN_StocktakeFreeze WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND UnfrozenAtUtc IS NULL;
  IF @FreezeId IS NULL THROW 58503,N'Kho của đợt kiểm kê này không ở trạng thái đóng.',1;
  UPDATE MES.FVN_StocktakeFreeze SET UnfrozenAtUtc=SYSUTCDATETIME(),UnfrozenBy=@ActorCode,UnfreezeReason=@Reason WHERE FreezeId=@FreezeId;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason)
  VALUES(@StocktakeId,'UNFROZEN',@ActorCode,CASE WHEN @Status IN('COUNTING','SUBMITTED','REJECTED') THEN N'[Đợt còn mở - phải đóng lại và kiểm tra drift] ' ELSE N'' END+@Reason);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
/* ---------- 8. Operations: Excel import, confirm match, variance reasons ---------- */
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ImportCounts',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ImportCounts AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ImportCounts
 @StocktakeId bigint,@ActorCode nvarchar(100),@Rows MES.FVN_StocktakeCountImportRow READONLY,@FileName nvarchar(260)=NULL,@AllOrNothing bit=1,
 @Applied int=0 OUTPUT,@Rejected int=0 OUTPUT,@ImportBatchId bigint=NULL OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @ActorCode=N'' THROW 58530,N'ActorCode là bắt buộc.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCKTAKE_UPLOAD','CREATE';
 IF NOT EXISTS(SELECT 1 FROM @Rows) THROW 58531,N'File không có dòng số liệu nào.',1;
 DECLARE @Result TABLE(RowNo int NOT NULL PRIMARY KEY,LocationNo nvarchar(100),PartNo nvarchar(100),LotNo nvarchar(120),StockState varchar(16),
  CountedQty decimal(19,6),Note nvarchar(500),StocktakeLineId bigint NULL,Status varchar(12) NOT NULL,Message nvarchar(400) NULL);
 DECLARE @Match TABLE(RowNo int NOT NULL PRIMARY KEY,LineId bigint NOT NULL,N int NOT NULL);
 DECLARE @Reason nvarchar(1000)=N'Import Excel: '+ISNULL(@FileName,N'(không tên)'),@Total int,@Commit bit=1;
 INSERT @Result(RowNo,LocationNo,PartNo,LotNo,StockState,CountedQty,Note,Status)
 SELECT RowNo,LTRIM(RTRIM(LocationNo)),LTRIM(RTRIM(PartNo)),LTRIM(RTRIM(LotNo)),UPPER(NULLIF(LTRIM(RTRIM(StockState)),'')),CountedQty,Note,'PENDING' FROM @Rows;
 SET @Total=@@ROWCOUNT;
 UPDATE @Result SET Status='REJECTED',Message=N'Số lượng đếm phải >= 0.' WHERE CountedQty<0;
 UPDATE @Result SET Status='REJECTED',Message=N'StockState không hợp lệ.'
 WHERE Status='PENDING' AND StockState IS NOT NULL AND StockState NOT IN('AVAILABLE','QUARANTINE','WIP','FG','BLOCKED');
 CREATE TABLE #CountInput(StocktakeLineId bigint NOT NULL PRIMARY KEY,Qty decimal(19,6) NOT NULL,Note nvarchar(1000) NULL);
 CREATE TABLE #CountRejected(StocktakeLineId bigint NOT NULL,ErrorCode int NOT NULL,Message nvarchar(400) NOT NULL);
 CREATE TABLE #L(StocktakeLineId bigint NOT NULL PRIMARY KEY,LocationNo nvarchar(100) NOT NULL,PartNo nvarchar(100) NOT NULL,LotNo nvarchar(120) NOT NULL,StockState varchar(16) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
   THROW 58422,N'Đợt kiểm kê không ở trạng thái COUNTING.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  INSERT #L(StocktakeLineId,LocationNo,PartNo,LotNo,StockState)
  SELECT StocktakeLineId,LocationNo,PartNo,LotNo,StockState FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND InventoryTransactionId IS NULL;
  CREATE INDEX IX_L_Key ON #L(LocationNo,PartNo,LotNo);
  INSERT @Match(RowNo,LineId,N)
  SELECT r.RowNo,MIN(l.StocktakeLineId),COUNT(*)
  FROM @Result r JOIN #L l ON l.LocationNo=r.LocationNo AND l.PartNo=r.PartNo AND l.LotNo=r.LotNo AND (r.StockState IS NULL OR l.StockState=r.StockState)
  WHERE r.Status='PENDING' GROUP BY r.RowNo;
  UPDATE r SET StocktakeLineId=CASE WHEN m.N=1 THEN m.LineId ELSE NULL END,
   Status=CASE WHEN m.N=1 THEN 'PENDING' ELSE 'REJECTED' END,
   Message=CASE WHEN m.N=1 THEN NULL ELSE N'Nhiều dòng cùng Location/Part/Lot; thêm cột StockState để chọn dòng.' END
  FROM @Result r JOIN @Match m ON m.RowNo=r.RowNo;
  UPDATE @Result SET Status='REJECTED',Message=N'Không có trong snapshot của đợt. Hàng thừa: dùng "Thêm dòng ngoài snapshot".'
  WHERE Status='PENDING' AND StocktakeLineId IS NULL;
  -- One file row per line: later duplicates are rejected.
  UPDATE r SET Status='REJECTED',Message=N'Trùng dòng kiểm kê với một dòng khác trong file (giữ dòng đầu tiên).'
  FROM @Result r
  WHERE r.Status='PENDING' AND EXISTS(SELECT 1 FROM @Result x WHERE x.StocktakeLineId=r.StocktakeLineId AND x.RowNo<r.RowNo AND x.Status='PENDING');
  INSERT #CountInput(StocktakeLineId,Qty,Note) SELECT StocktakeLineId,CountedQty,Note FROM @Result WHERE Status='PENDING';
  EXEC MES.usp_FVN_Stocktake_ApplyCounts @StocktakeId,@ActorCode,'COUNTED',@Reason,@Applied OUTPUT;
  UPDATE r SET Status='REJECTED',Message=j.Message FROM @Result r JOIN #CountRejected j ON j.StocktakeLineId=r.StocktakeLineId WHERE r.Status='PENDING';
  UPDATE @Result SET Status='APPLIED' WHERE Status='PENDING';
  SELECT @Rejected=COUNT(*) FROM @Result WHERE Status='REJECTED';
  SELECT @Applied=COUNT(*) FROM @Result WHERE Status='APPLIED';
  IF @AllOrNothing=1 AND @Rejected>0
  BEGIN
   SET @Commit=0;
   ROLLBACK TRANSACTION;
   UPDATE @Result SET Status='NOT_APPLIED',Message=N'Không ghi vì file còn dòng lỗi (chế độ tất cả hoặc không).' WHERE Status='APPLIED';
   SET @Applied=0;
  END
  ELSE
  BEGIN
   INSERT MES.FVN_StocktakeImportBatch(StocktakeId,FileName,RowCountInFile,AppliedCount,RejectedCount,ImportedBy) VALUES(@StocktakeId,@FileName,@Total,@Applied,@Rejected,@ActorCode);
   SET @ImportBatchId=SCOPE_IDENTITY();
   INSERT MES.FVN_StocktakeEvent(StocktakeId,EventType,ActorCode,Reason)
   VALUES(@StocktakeId,'IMPORTED',@ActorCode,LEFT(N'Batch '+CONVERT(nvarchar(20),@ImportBatchId)+N': '+ISNULL(@FileName,N'')+N' - ghi '+CONVERT(nvarchar(20),@Applied)+N', từ chối '+CONVERT(nvarchar(20),@Rejected),1000));
   COMMIT TRANSACTION;
  END;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
 SELECT RowNo,LocationNo,PartNo,LotNo,StockState,CountedQty,StocktakeLineId,Status,Message FROM @Result ORDER BY RowNo;
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_ConfirmMatch',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_ConfirmMatch AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_ConfirmMatch
 @StocktakeId bigint,@ActorCode nvarchar(100),@LineIds MES.FVN_StocktakeLineIdList READONLY,@AllUncounted bit=0,
 @Confirmed int=0 OUTPUT,@SkippedDrift int=0 OUTPUT,@SkippedOther int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 -- "Counted = system quantity" for UNCOUNTED lines. This reveals the expected quantity to whoever confirms, so it is a reviewer action
 -- (WAREHOUSE.STOCKTAKE_UPLOAD.CONFIRM) and the confirmer counts as a counter for four-eyes. Drifted lines are skipped: rebase them first.
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @ActorCode=N'' THROW 58532,N'ActorCode là bắt buộc.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCKTAKE_UPLOAD','CONFIRM';
 IF @AllUncounted=0 AND NOT EXISTS(SELECT 1 FROM @LineIds) THROW 58533,N'Chưa chọn dòng nào để xác nhận khớp.',1;
 DECLARE @Requested int,@Eligible int,@Applied int=0;
 CREATE TABLE #CountInput(StocktakeLineId bigint NOT NULL PRIMARY KEY,Qty decimal(19,6) NOT NULL,Note nvarchar(1000) NULL);
 CREATE TABLE #CountRejected(StocktakeLineId bigint NOT NULL,ErrorCode int NOT NULL,Message nvarchar(400) NOT NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='COUNTING')
   THROW 58422,N'Đợt kiểm kê không ở trạng thái COUNTING.',1;
  EXEC MES.usp_FVN_Stocktake_RequireFreeze @StocktakeId,0;
  SELECT @Requested=CASE WHEN @AllUncounted=1 THEN (SELECT COUNT(*) FROM MES.FVN_StocktakeLine WHERE StocktakeId=@StocktakeId AND InventoryTransactionId IS NULL)
                         ELSE (SELECT COUNT(*) FROM @LineIds) END;
  INSERT #CountInput(StocktakeLineId,Qty,Note)
  SELECT l.StocktakeLineId,l.ExpectedQty,N'Xác nhận khớp tồn hệ thống'
  FROM MES.FVN_StocktakeLine l
  JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
  WHERE l.StocktakeId=@StocktakeId AND l.InventoryTransactionId IS NULL AND l.CountedQty IS NULL AND l.IsUnexpected=0 AND d.DriftQty=0
   AND (@AllUncounted=1 OR EXISTS(SELECT 1 FROM @LineIds x WHERE x.StocktakeLineId=l.StocktakeLineId));
  SET @Eligible=@@ROWCOUNT;
  SELECT @SkippedDrift=COUNT(*)
  FROM MES.FVN_StocktakeLine l JOIN MES.vw_FVN_StocktakeLineDrift d ON d.StocktakeLineId=l.StocktakeLineId
  WHERE l.StocktakeId=@StocktakeId AND l.InventoryTransactionId IS NULL AND l.CountedQty IS NULL AND d.DriftQty<>0
   AND (@AllUncounted=1 OR EXISTS(SELECT 1 FROM @LineIds x WHERE x.StocktakeLineId=l.StocktakeLineId));
  SET @SkippedOther=@Requested-@Eligible-@SkippedDrift;
  IF @SkippedOther<0 SET @SkippedOther=0;
  IF @Eligible>0 EXEC MES.usp_FVN_Stocktake_ApplyCounts @StocktakeId,@ActorCode,'CONFIRMED_MATCH',N'Xác nhận khớp tồn hệ thống',@Applied OUTPUT;
  SET @Confirmed=@Applied;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_SetVarianceReason',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_SetVarianceReason AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_SetVarianceReason
 @StocktakeId bigint,@ActorCode nvarchar(100),@Reasons MES.FVN_StocktakeLineReason READONLY,@Updated int=0 OUTPUT
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 -- Reasons are written at the approval step (status SUBMITTED) by the reviewer, who can see the variance; the blind counter cannot.
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @ActorCode=N'' THROW 58534,N'ActorCode là bắt buộc.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccessById @StocktakeId,@ActorCode,'WAREHOUSE.STOCK_ADJUST','APPROVE';
 IF NOT EXISTS(SELECT 1 FROM @Reasons) THROW 58522,N'Chưa có dòng lý do nào.',1;
 IF EXISTS(SELECT 1 FROM @Reasons WHERE NULLIF(LTRIM(RTRIM(Reason)),N'') IS NULL) THROW 58523,N'Lý do không được để trống.',1;
 DECLARE @T TABLE(StocktakeLineId bigint NOT NULL PRIMARY KEY,Reason nvarchar(1000) NOT NULL,CountedQty decimal(19,6) NULL);
 BEGIN TRY
  BEGIN TRANSACTION;
  IF NOT EXISTS(SELECT 1 FROM MES.FVN_StocktakeHeader WITH(UPDLOCK,HOLDLOCK) WHERE StocktakeId=@StocktakeId AND Status='SUBMITTED')
   THROW 58521,N'Chỉ ghi lý do chênh lệch khi đợt ở trạng thái SUBMITTED (bước duyệt).',1;
  INSERT @T(StocktakeLineId,Reason,CountedQty)
  SELECT l.StocktakeLineId,LTRIM(RTRIM(r.Reason)),l.CountedQty
  FROM @Reasons r JOIN MES.FVN_StocktakeLine l ON l.StocktakeLineId=r.StocktakeLineId AND l.StocktakeId=@StocktakeId
  WHERE l.CountedQty IS NOT NULL AND l.VarianceQty<>0 AND l.InventoryTransactionId IS NULL;
  UPDATE l SET VarianceReason=t.Reason,VarianceReasonBy=@ActorCode,VarianceReasonAtUtc=SYSUTCDATETIME()
  FROM MES.FVN_StocktakeLine l JOIN @T t ON t.StocktakeLineId=l.StocktakeLineId;
  SET @Updated=@@ROWCOUNT;
  INSERT MES.FVN_StocktakeEvent(StocktakeId,StocktakeLineId,EventType,ActorCode,CountedQty,Reason)
  SELECT @StocktakeId,t.StocktakeLineId,'REASON_SET',@ActorCode,t.CountedQty,t.Reason FROM @T t;
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
IF OBJECT_ID(N'MES.usp_FVN_Stocktake_SetPolicy',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_Stocktake_SetPolicy AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_Stocktake_SetPolicy
 @SiteCode nvarchar(30),@AreaCode varchar(8)='*',@ActorCode nvarchar(100),
 @RecountThresholdPct decimal(9,4),@RecountThresholdQty decimal(19,6)=NULL,@ReasonRequiredAbovePct decimal(9,4)=0,
 @RequireFreeze bit=1,@RecountByDifferentPerson bit=1,@EnforceSqlPermission bit=1
AS
BEGIN
 SET NOCOUNT ON; SET XACT_ABORT ON;
 SET @SiteCode=UPPER(LTRIM(RTRIM(ISNULL(@SiteCode,N''))));
 SET @AreaCode=UPPER(LTRIM(RTRIM(ISNULL(@AreaCode,'*'))));
 SET @ActorCode=LTRIM(RTRIM(ISNULL(@ActorCode,N'')));
 IF @SiteCode=N'' OR @ActorCode=N'' THROW 58550,N'SiteCode và ActorCode là bắt buộc.',1;
 IF @AreaCode NOT IN('*','PART','WIP','FG') THROW 58551,N'AreaCode chỉ nhận *, PART, WIP hoặc FG.',1;
 IF @RecountThresholdPct IS NULL OR @RecountThresholdPct<0 OR @RecountThresholdPct>1000 OR @ReasonRequiredAbovePct IS NULL OR @ReasonRequiredAbovePct<0 OR @ReasonRequiredAbovePct>1000
  OR (@RecountThresholdQty IS NOT NULL AND @RecountThresholdQty<=0)
  THROW 58552,N'Ngưỡng không hợp lệ (phần trăm 0..1000, số lượng > 0 hoặc NULL).',1;
 IF NOT EXISTS(SELECT 1 FROM dbo.FVN_PCTPSite WHERE SiteCode=@SiteCode AND IsActive=1) THROW 58553,N'Site không hoạt động.',1;
 EXEC MES.usp_FVN_Stocktake_DemandAccess @ActorCode,'WAREHOUSE.STOCKTAKE_POLICY','ADMIN',@SiteCode,NULL,NULL;
 BEGIN TRY
  BEGIN TRANSACTION;
  UPDATE MES.FVN_StocktakePolicy WITH(UPDLOCK,HOLDLOCK)
  SET RecountThresholdPct=@RecountThresholdPct,RecountThresholdQty=@RecountThresholdQty,ReasonRequiredAbovePct=@ReasonRequiredAbovePct,
   RequireFreeze=@RequireFreeze,RecountByDifferentPerson=@RecountByDifferentPerson,EnforceSqlPermission=@EnforceSqlPermission,
   UpdatedAtUtc=SYSUTCDATETIME(),UpdatedBy=@ActorCode
  WHERE SiteCode=@SiteCode AND AreaCode=@AreaCode;
  IF @@ROWCOUNT=0
   INSERT MES.FVN_StocktakePolicy(SiteCode,AreaCode,RecountThresholdPct,RecountThresholdQty,ReasonRequiredAbovePct,RequireFreeze,RecountByDifferentPerson,EnforceSqlPermission,UpdatedBy)
   VALUES(@SiteCode,@AreaCode,@RecountThresholdPct,@RecountThresholdQty,@ReasonRequiredAbovePct,@RequireFreeze,@RecountByDifferentPerson,@EnforceSqlPermission,@ActorCode);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
/* ---------- 9. Permissions: new functions and grants so current users keep working ---------- */
IF OBJECT_ID(N'SEC.FunctionCatalog',N'U') IS NOT NULL AND OBJECT_ID(N'SEC.RoleFunctionPermission',N'U') IS NOT NULL
BEGIN
 BEGIN TRY
  BEGIN TRANSACTION;
  DECLARE @F TABLE(FunctionCode varchar(100) PRIMARY KEY,FunctionName nvarchar(200),SortOrder int);
  INSERT @F VALUES
   ('WAREHOUSE.STOCKTAKE_FREEZE',N'Đóng / mở kho khi kiểm kê (khoá giao dịch)',41),
   ('WAREHOUSE.STOCKTAKE_UPLOAD',N'Upload số liệu kiểm kê / xác nhận khớp',42),
   ('WAREHOUSE.STOCKTAKE_POLICY',N'Chính sách chênh lệch kiểm kê',43);
  INSERT SEC.FunctionCatalog(FunctionCode,ModuleCode,FunctionName,ParentFunctionCode,SortOrder,IsActive)
  SELECT f.FunctionCode,'WAREHOUSE',f.FunctionName,NULL,f.SortOrder,1 FROM @F f
  WHERE NOT EXISTS(SELECT 1 FROM SEC.FunctionCatalog c WHERE c.FunctionCode=f.FunctionCode);

  DECLARE @G TABLE(SourceAction varchar(20),FunctionCode varchar(100),ActionCode varchar(20));
  -- Roles that may approve stocktakes: close/open the warehouse and confirm matches.
  INSERT @G VALUES('APPROVE','WAREHOUSE.STOCKTAKE_FREEZE','VIEW'),('APPROVE','WAREHOUSE.STOCKTAKE_FREEZE','CONFIRM'),('APPROVE','WAREHOUSE.STOCKTAKE_FREEZE','CANCEL'),
                  ('APPROVE','WAREHOUSE.STOCKTAKE_UPLOAD','VIEW'),('APPROVE','WAREHOUSE.STOCKTAKE_UPLOAD','CONFIRM'),
  -- Roles that may count: upload count files.
                  ('EDIT','WAREHOUSE.STOCKTAKE_UPLOAD','VIEW'),('EDIT','WAREHOUSE.STOCKTAKE_UPLOAD','CREATE');
  INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
  SELECT DISTINCT p.RoleId,g.FunctionCode,g.ActionCode,1
  FROM @G g JOIN SEC.RoleFunctionPermission p ON p.FunctionCode='WAREHOUSE.STOCK_ADJUST' AND p.ActionCode=g.SourceAction AND p.IsAllowed=1
  WHERE EXISTS(SELECT 1 FROM SEC.ActionCatalog a WHERE a.ActionCode=g.ActionCode)
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=p.RoleId AND x.FunctionCode=g.FunctionCode AND x.ActionCode=g.ActionCode);
  -- Policy administration: SYSTEM_ADMIN only (precedent: migration 159). Grant further roles in the permission matrix.
  INSERT SEC.RoleFunctionPermission(RoleId,FunctionCode,ActionCode,IsAllowed)
  SELECT r.RoleId,'WAREHOUSE.STOCKTAKE_POLICY',a.ActionCode,1
  FROM SEC.Role r CROSS JOIN SEC.ActionCatalog a
  WHERE r.RoleCode='SYSTEM_ADMIN' AND a.ActionCode IN('VIEW','ADMIN')
   AND NOT EXISTS(SELECT 1 FROM SEC.RoleFunctionPermission x WHERE x.RoleId=r.RoleId AND x.FunctionCode='WAREHOUSE.STOCKTAKE_POLICY' AND x.ActionCode=a.ActionCode);
  COMMIT TRANSACTION;
 END TRY
 BEGIN CATCH
  IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
  THROW;
 END CATCH
END;
GO
/* Chỉ ghi sổ khi các đối tượng ứng dụng đọc đã thật sự có; batch nào lỗi phía trên thì KHÔNG được ghi "206" (trước đây vẫn ghi, ứng dụng tưởng đã cài). */
IF COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'IsFrozen') IS NULL OR COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'FrozenAtUtc') IS NULL
   OR COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'FrozenBy') IS NULL OR COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'RecountRequiredLineCount') IS NULL
   OR COL_LENGTH(N'MES.vw_FVN_StocktakeSummary',N'ReasonMissingLineCount') IS NULL
   OR OBJECT_ID(N'MES.vw_FVN_StocktakeLineControl',N'V') IS NULL OR OBJECT_ID(N'MES.fn_FVN_StocktakePolicy',N'IF') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_Stocktake_Freeze',N'P') IS NULL OR OBJECT_ID(N'MES.usp_FVN_Stocktake_SetPolicy',N'P') IS NULL
 THROW 58499,N'Migration 206 CHƯA hoàn tất: có batch phía trên bị lỗi (xem lỗi đỏ đầu tiên trong Messages). Không ghi sổ 206. Sửa lỗi rồi chạy lại script (chạy lại an toàn).',1;
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='206')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName)
 VALUES('206',N'MES stocktake controls: warehouse freeze, SQL-side permission, variance policy, Excel import');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='206';
GO
