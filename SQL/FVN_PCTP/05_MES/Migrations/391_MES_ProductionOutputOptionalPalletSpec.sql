/* 391 - Thành phẩm: quy cách palet KHÔNG còn bắt buộc.
   Quy tắc: có quy cách palet (SL / palet > 0) thì sinh được tem palet (FULL / SINGLE); không có thì chỉ sinh tem thùng (CARTON).
   Quy cách thùng (SL / thùng) vẫn bắt buộc. Cùng quy tắc với C# OutputLabelModePolicy.

   Thay đổi:
   1. MES.FVN_ProductionPackSpec.QtyPerPallet: NOT NULL -> NULL; CHECK mới chỉ ràng buộc khi có giá trị (1..9999).
   2. MES.usp_FVN_ProductionOutputDestinationRule_Save: bỏ điều kiện "SL / palet phải có ở rule hoặc master".
   3. MES.usp_FVN_ProductionOutputDistribution_Save: dòng không có quy cách palet chỉ được lưu với labelMode=CARTON
      (FULL / SINGLE bị từ chối 67210); dòng CARTON được thay QtyPerPallet bằng SL dòng (tối đa 9999 lúc lưu, sau đó
      SaveWithLabels đặt lại = SL dòng như mọi dòng CARTON hiện có), nên PackagePlan / PackageBuild / bảng dòng giữ nguyên.
   Không đổi dữ liệu đã có. Vá định nghĩa theo mẫu của 234/271: mỗi đoạn phải khớp đúng 1 lần, nếu không migration dừng và KHÔNG ghi sổ.
   Rollback: Rollback/391_ROLLBACK.sql. SQL Server 2016 RTM. */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 67211,N'Migration 391 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='390') THROW 67212,N'Cần migration 390 trước 391.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='391') THROW 67213,N'Migration 391 đã được ghi nhận; không chạy lại.',1;
IF OBJECT_ID(N'MES.FVN_ProductionPackSpec',N'U') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOutputDestinationRule_Save',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save',N'P') IS NULL
   OR OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_SaveWithLabels',N'P') IS NULL
    THROW 67214,N'Thiếu bảng/thủ tục nền của phân chia thành phẩm (250/254/256/257).',1;
GO
IF OBJECT_ID(N'MES.FVN_Migration391Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Migration391Backup
    (
        ModuleName sysname NOT NULL CONSTRAINT PK_FVN_Migration391Backup PRIMARY KEY,
        DefinitionBefore nvarchar(max) NOT NULL,
        BackedUpAtUtc datetime2(3) NOT NULL CONSTRAINT DF_FVN_Migration391Backup_At DEFAULT SYSUTCDATETIME()
    );
GO
/* ---------- 1. FVN_ProductionPackSpec.QtyPerPallet cho phép NULL ---------- */
IF EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionPackSpec') AND name=N'QtyPerPallet' AND is_nullable=0)
BEGIN
    IF EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionPackSpec') AND name=N'CK_MES_FVN_ProductionPackSpec_Qty')
        ALTER TABLE MES.FVN_ProductionPackSpec DROP CONSTRAINT CK_MES_FVN_ProductionPackSpec_Qty;
    ALTER TABLE MES.FVN_ProductionPackSpec ALTER COLUMN QtyPerPallet int NULL;
END
GO
IF NOT EXISTS(SELECT 1 FROM sys.check_constraints WHERE parent_object_id=OBJECT_ID(N'MES.FVN_ProductionPackSpec') AND name=N'CK_MES_FVN_ProductionPackSpec_Qty')
    ALTER TABLE MES.FVN_ProductionPackSpec WITH CHECK ADD CONSTRAINT CK_MES_FVN_ProductionPackSpec_Qty
        CHECK (QtyPerCarton BETWEEN 1 AND 9999 AND (QtyPerPallet IS NULL OR QtyPerPallet BETWEEN 1 AND 9999));
GO
/* ---------- 2. DestinationRule_Save: bỏ yêu cầu bắt buộc SL / palet ---------- */
DECLARE @name sysname=N'MES.usp_FVN_ProductionOutputDestinationRule_Save';
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@name,N'P')),@p int,@e int,@pk int;
DECLARE @a nvarchar(200)=N'OR COALESCE(@QtyPerPallet,(SELECT QtyPerPallet FROM MES.FVN_ProductionPackSpec';
IF @def IS NULL THROW 67215,N'Không đọc được định nghĩa DestinationRule_Save.',1;
IF CHARINDEX(N'/* 391',@def)=0
BEGIN
    SET @p=CHARINDEX(@a,@def);
    IF @p=0 OR CHARINDEX(@a,@def,@p+1)>0
        THROW 67216,N'DestinationRule_Save: đoạn kiểm tra SL / palet phải khớp đúng 1 lần; định nghĩa đã đổi, cần xem tay.',1;
    SET @e=CHARINDEX(N'IS NULL',@def,@p);
    IF @e=0 THROW 67217,N'DestinationRule_Save: không tìm thấy điểm kết thúc đoạn kiểm tra SL / palet.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_Migration391Backup WHERE ModuleName=@name)
        INSERT MES.FVN_Migration391Backup(ModuleName,DefinitionBefore) VALUES(@name,@def);
    SET @def=STUFF(@def,@p,@e+LEN(N'IS NULL')-@p,N'/* 391: SL / palet không bắt buộc; không có thì chỉ sinh tem thùng */');
    SET @pk=CHARINDEX(N'PROCEDURE',@def);
    IF @pk=0 THROW 67218,N'DestinationRule_Save: không tìm thấy từ khóa PROCEDURE.',1;
    SET @def=N'ALTER '+SUBSTRING(@def,@pk,2147483647);
    EXEC(@def);
END
GO
/* ---------- 3. Distribution_Save: dòng không có quy cách palet chỉ được CARTON ---------- */
DECLARE @name sysname=N'MES.usp_FVN_ProductionOutputDistribution_Save';
DECLARE @def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@name,N'P')),@p int,@pk int;
DECLARE @a nvarchar(300)=N'IF EXISTS (SELECT 1 FROM #Resolved WHERE QtyPerCarton IS NULL OR QtyPerPallet IS NULL OR QtyPerCarton<=0 OR QtyPerPallet<=0)';
DECLARE @ins nvarchar(max)=N'/* 391: không có quy cách palet thì chỉ sinh tem thùng (CARTON); FULL / SINGLE cần quy cách palet */
        IF EXISTS (SELECT 1 FROM #Resolved r
                   WHERE r.QtyPerCarton>0 AND (r.QtyPerPallet IS NULL OR r.QtyPerPallet<=0)
                     AND ISNULL((SELECT TOP (1) j.LabelMode
                                 FROM OPENJSON(@LinesJson) WITH ([LineNo] int ''$.lineNo'', LabelMode varchar(10) ''$.labelMode'') j
                                 WHERE j.[LineNo]=r.[LineNo]),''FULL'')<>''CARTON'')
            THROW 67210, ''Mã hàng chưa có quy cách palet: chỉ được sinh tem thùng (CARTON), không sinh tem palet.'', 1;
        UPDATE r SET QtyPerPallet=CASE WHEN r.Qty>9999 THEN 9999 ELSE CONVERT(int,r.Qty) END
        FROM #Resolved r WHERE r.QtyPerCarton>0 AND (r.QtyPerPallet IS NULL OR r.QtyPerPallet<=0);
        ';
IF @def IS NULL THROW 67219,N'Không đọc được định nghĩa Distribution_Save.',1;
IF CHARINDEX(N'/* 391',@def)=0
BEGIN
    SET @p=CHARINDEX(@a,@def);
    IF @p=0 OR CHARINDEX(@a,@def,@p+1)>0
        THROW 67220,N'Distribution_Save: đoạn kiểm tra pack spec phải khớp đúng 1 lần; định nghĩa đã đổi, cần xem tay.',1;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_Migration391Backup WHERE ModuleName=@name)
        INSERT MES.FVN_Migration391Backup(ModuleName,DefinitionBefore) VALUES(@name,@def);
    SET @def=STUFF(@def,@p,0,@ins);
    SET @pk=CHARINDEX(N'PROCEDURE',@def);
    IF @pk=0 THROW 67221,N'Distribution_Save: không tìm thấy từ khóa PROCEDURE.',1;
    SET @def=N'ALTER '+SUBSTRING(@def,@pk,2147483647);
    EXEC(@def);
END
GO
/* ---------- Kiểm tra sau khi vá, rồi ghi sổ ---------- */
IF CHARINDEX(N'/* 391',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDestinationRule_Save',N'P')))=0
   OR CHARINDEX(N'/* 391',OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ProductionOutputDistribution_Save',N'P')))=0
   OR EXISTS(SELECT 1 FROM sys.columns WHERE object_id=OBJECT_ID(N'MES.FVN_ProductionPackSpec') AND name=N'QtyPerPallet' AND is_nullable=0)
    THROW 67222,N'391 chưa áp dụng đủ; KHÔNG ghi sổ migration.',1;
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('391',N'Thành phẩm: quy cách palet không bắt buộc (có thì tem palet, không có thì chỉ tem thùng)');
PRINT N'391 đã áp dụng.';
GO
