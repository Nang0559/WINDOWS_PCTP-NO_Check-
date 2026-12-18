/* OPS_ENABLE_NEW_TEM_PREFIX (Ops, KHÔNG phải migration tự chạy, không ghi vào FVN_SchemaMigration) - Bật phát hành tem mới theo từng loại: COMPONENT (FVN|), WIP (FVNWIP|), FG (FVNFG|).
   Tiền tố bán thành phẩm đã chốt: FVNWIP (không phải FVNWWIP).

   Cách dùng: chạy trên bản sao DB trước, rồi DB thật. Mặc định @Apply=0 chỉ in kết quả kiểm tra điều kiện, không đổi gì.
   Thứ tự bật: COMPONENT -> WIP -> FG, mỗi loại một lần chạy, sau mỗi loại in thử một tem và quét lại.
   Rollback từng loại:  EXEC dbo.usp_FVN_QrPrefix_SetEmit @Kind='<loại>', @Emit=0, @ActorCode=N'<tên>';
   (tem đã in theo tiền tố mới vẫn đọc được vì tiền tố cũ và mới đều nằm trong bảng đăng ký.)

   Điều kiện chặn (script dừng, không bật):
   1. Migration 348..354 phải có trong MES.FVN_SchemaMigration.
   2. Còn module SQL đọc 'FVN-HU:' chưa được 351 vá và không nằm trong danh sách cố ý giữ => dừng (FG và WIP).
   3. COMPONENT: LEGACY_HU_TRANSFORM_MODE phải là BLOCK (hoặc @LegacyComponentSplitUnused=1 khi không muốn chặn thành phẩm), vì usp_FVN_ComponentHU_Split/Merge/SplitMulti cũ vẫn phát FVN1| và tự tính
      số tem theo tiền tố riêng; để chúng chạy song song với FVN| sẽ làm trùng số tem.
   4. Phải truyền @ReadersDeployed=1: xác nhận bản C# có QrKindRegistry (migration 348+) đã triển khai trên MỌI máy trạm.
   Cần sysadmin hoặc quyền sửa dbo.FVN_QrPrefix. SQL Server 2016 RTM. */
SET NOCOUNT ON; SET XACT_ABORT ON;
GO
DECLARE @Kind varchar(20)      = 'COMPONENT';          -- COMPONENT | WIP | FG
DECLARE @Actor nvarchar(128)   = N'<ten-nguoi-thuc-hien>';
DECLARE @ReadersDeployed bit   = 0;                     -- đặt 1 khi đã xác nhận mọi máy trạm chạy bản C# mới
DECLARE @LegacyComponentSplitUnused bit = 0;            -- chỉ cho COMPONENT: 1 = đã xác nhận 3 thủ tục tách/ghép cũ không còn ai gọi
DECLARE @Apply bit             = 0;                     -- 0 = chỉ kiểm tra; 1 = bật thật

IF DB_NAME()<>N'FVN_PCTP' THROW 65400,N'Chỉ chạy trong FVN_PCTP.',1;
IF @Kind NOT IN('COMPONENT','WIP','FG') THROW 65401,N'@Kind phải là COMPONENT, WIP hoặc FG.',1;
IF @Actor LIKE N'<%' THROW 65402,N'Điền @Actor trước khi chạy.',1;

DECLARE @problems TABLE(Seq int IDENTITY(1,1), Problem nvarchar(500));

/* 1. Migration nền */
DECLARE @v TABLE(V varchar(8)); INSERT @v VALUES('348'),('349'),('350'),('351'),('352'),('353'),('354');
INSERT @problems(Problem)
SELECT N'Thiếu migration '+V FROM @v v WHERE NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration m WHERE m.MigrationVersion=v.V);

/* 2. Reader SQL còn hard-code 'FVN-HU:' (giống danh sách cuối 351). Bộ ghi cố ý giữ: phát FVN1|/FVN-HU: nhưng đọc được bằng alias. */
IF @Kind IN('FG','WIP')
BEGIN
    INSERT @problems(Problem)
    SELECT N'Reader chưa vá 351: '+s.name+N'.'+o.name
    FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id JOIN sys.schemas s ON s.schema_id=o.schema_id
    WHERE m.definition LIKE N'%FVN-HU:%' AND m.definition NOT LIKE N'%/* 351 */%' AND m.definition NOT LIKE N'%/* 352 */%'
      AND m.definition NOT LIKE N'%FVNFG|%'   -- đã nhận FVNFG| (trigger lifecycle, ScanAndAllocate...)
      AND o.name NOT IN(N'usp_FVN_HandlingUnitOperation_CreateOutput',N'usp_FVN_ComponentLot_SyncTemHandlingUnit',N'usp_FVN_HandlingUnit_AllocateQr',
                        N'usp_FVN_HandlingUnit_Create',N'usp_FVN_ComponentTem_Split',N'usp_FVN_FgHU_SplitMulti',
                        N'usp_FVN_ComponentHU_Split',N'usp_FVN_ComponentHU_Merge',N'usp_FVN_ComponentHU_SplitMulti',
                        N'usp_FVN_FgManualCombine'); -- FgManualCombine: 'FVN-HU:' chỉ nằm trong comment (đã kiểm trên DB thật 2026-12-17)
END

/* 3. COMPONENT: đường tách/ghép cũ phải bị chặn */
IF @Kind='COMPONENT'
BEGIN
    /* BLOCK là cờ chung cho cả thành phẩm: bật nó khi WP4 chưa xong sẽ chặn ghép/tách thành phẩm cũ (THROW 59820).
       Vì vậy cho phép đường thay thế: xác nhận tay rằng 3 thủ tục cũ không còn ai gọi (C# không có form nào gọi; job/báo cáo thì phải tự kiểm). */
    IF ISNULL((SELECT FlagValue FROM MES.FVN_HandlingUnitFeatureFlag WHERE FlagCode='LEGACY_HU_TRANSFORM_MODE'),'WARN')<>'BLOCK'
       AND ISNULL(@LegacyComponentSplitUnused,0)<>1
        INSERT @problems(Problem) VALUES(N'Tách/ghép linh kiện cũ (usp_FVN_ComponentHU_Split/Merge/SplitMulti) còn phát FVN1| với số tem riêng: cần LEGACY_HU_TRANSFORM_MODE=BLOCK, hoặc đặt @LegacyComponentSplitUnused=1 sau khi xác nhận không còn nơi nào gọi chúng.');
    SELECT N'Module SQL đang tham chiếu 3 thủ tục tách/ghép cũ' AS Section, OBJECT_SCHEMA_NAME(d.referencing_id)+N'.'+OBJECT_NAME(d.referencing_id) AS Referencer, d.referenced_entity_name
    FROM sys.sql_expression_dependencies d
    WHERE d.referenced_entity_name IN(N'usp_FVN_ComponentHU_Split',N'usp_FVN_ComponentHU_Merge',N'usp_FVN_ComponentHU_SplitMulti');
    SELECT N'SQL Agent job tham chiếu' AS Section, j.name AS JobName, s.step_name
    FROM msdb.dbo.sysjobsteps s JOIN msdb.dbo.sysjobs j ON j.job_id=s.job_id
    WHERE s.command LIKE N'%usp_FVN_ComponentHU_Split%' OR s.command LIKE N'%usp_FVN_ComponentHU_Merge%';
END

/* 4. Thứ tự giữa các loại: WIP và FG chỉ bật sau COMPONENT */
IF @Kind IN('WIP','FG')
   AND NOT EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind='COMPONENT' AND IsLegacy=0 AND IsEmitted=1 AND Prefix LIKE N'%|')
    INSERT @problems(Problem) VALUES(N'Chưa bật COMPONENT; bật theo thứ tự COMPONENT -> WIP -> FG.');
IF @Kind='FG'
   AND NOT EXISTS(SELECT 1 FROM dbo.FVN_QrPrefix WHERE Kind='WIP' AND IsLegacy=0 AND IsEmitted=1 AND Prefix LIKE N'%|')
    INSERT @problems(Problem) VALUES(N'Chưa bật WIP; bật theo thứ tự COMPONENT -> WIP -> FG.');

IF ISNULL(@ReadersDeployed,0)<>1
    INSERT @problems(Problem) VALUES(N'Chưa xác nhận @ReadersDeployed=1 (bản C# mới trên mọi máy trạm).');

SELECT N'KIỂM TRA ĐIỀU KIỆN' AS Section, @Kind AS Kind, Seq, Problem FROM @problems ORDER BY Seq;
SELECT Prefix,Kind,IsLegacy,IsEmitted FROM dbo.FVN_QrPrefix ORDER BY Kind,IsLegacy;

IF EXISTS(SELECT 1 FROM @problems)
BEGIN
    PRINT N'KHÔNG bật: còn điều kiện chưa đạt (xem bảng trên).';
    RETURN;
END
IF ISNULL(@Apply,0)=0
BEGIN
    PRINT N'Đạt điều kiện. Đặt @Apply=1 để bật.';
    RETURN;
END

EXEC dbo.usp_FVN_QrPrefix_SetEmit @Kind=@Kind,@Emit=1,@ActorCode=@Actor,@ReaderDeployed=1,
     @Note=N'OPS_ENABLE_NEW_TEM_PREFIX: bật phát hành tem mới (FVNWIP đã chốt)';
PRINT N'Đã bật. Máy trạm nạp lại công tắc khi khởi động lại ứng dụng.';
GO
