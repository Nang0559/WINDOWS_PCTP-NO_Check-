/* 455: Cho tiêu hao MỘT PHẦN thùng tại 30-WIP.
   Chỉ sửa trigger MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle, đúng 2 chỗ:
     A) guard 60061: "phải tiêu hao toàn bộ" -> "không được vượt số còn lại";
     B) chỉ chuyển lifecycle sang CONSUMED khi thùng đã hết (còn dư thì giữ nguyên để in tem lẻ 447 và dùng tiếp).
   Guard 60060 (xuất sang WIP) và 60064 (NG return) giữ nguyên. Không sửa dữ liệu cũ.
   Chạy lại được. Rollback: Rollback/455_ROLLBACK.sql. Chạy: sqlcmd -b -f 65001 */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME() NOT IN(N'FVN_PCTP',N'FVN_PCTP_QA') THROW 65500,N'Sai database.',1;
IF @@TRANCOUNT<>0 THROW 65501,N'Session đang có transaction mở.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='455' AND MigrationName<>N'Allow partial WIP consume')
 THROW 65502,N'Số 455 đã được dùng.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='447')
 THROW 65503,N'Cần migration 447 (tem lẻ) trước.',1;

BEGIN TRY
BEGIN TRANSACTION;
DECLARE @Name nvarchar(400)=N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',@Id int,@Def nvarchar(max),@New nvarchar(max),
 @k nvarchar(100),@t int,@r int,@s int,@e int,@i int,@next nvarchar(40),@block nvarchar(max),@lock int;
EXEC @lock=sys.sp_getapplock @Resource=N'FVN_Migration_455',@LockMode='Exclusive',@LockOwner='Transaction',@LockTimeout=10000;
IF @lock<0 THROW 65504,N'Đang có phiên khác chạy 455.',1;
SET @Id=OBJECT_ID(@Name,N'TR');
IF @Id IS NULL THROW 65510,N'Không thấy trigger lifecycle (migration 300).',1;
SET @Def=OBJECT_DEFINITION(@Id);

IF CHARINDEX(N'/*M455A*/',@Def)>0 AND CHARINDEX(N'/*M455B*/',@Def)>0
 PRINT '455: trigger da va, khong doi gi.';
ELSE
BEGIN
 IF CHARINDEX(N'/*M455A*/',@Def)>0 OR CHARINDEX(N'/*M455B*/',@Def)>0
  THROW 65511,N'Trigger chỉ có một nửa bản vá; kiểm tra thủ công.',1;
 IF EXISTS(SELECT 1 FROM sys.triggers WHERE object_id=@Id AND is_disabled=1)
  OR EXISTS(SELECT 1 FROM sys.trigger_events WHERE object_id=@Id AND (is_first=1 OR is_last=1))
  OR EXISTS(SELECT 1 FROM sys.sql_modules WHERE object_id=@Id AND (uses_ansi_nulls=0 OR uses_quoted_identifier=0))
  THROW 65512,N'Trigger đang tắt, có thứ tự First/Last hoặc SET option khác. Không sửa gì.',1;

 /* Neo theo mã lỗi/khóa, không theo câu thông báo (câu "phải tách HU trước" có 3 chỗ). */
 SET @k=N'THROW 60061,';
 IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@k,N'')))/DATALENGTH(@k)<>1
  THROW 65513,N'Không có đúng 1 câu THROW 60061.',1;
 SET @k=N'M300-CONSUME-';
 IF (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@k,N'')))/DATALENGTH(@k)<>2
  THROW 65514,N'Nhánh CONSUMED khác giả định.',1;

 /* A: thay nguyên khối IF EXISTS ... THROW 60061 ...,1; */
 SET @t=CHARINDEX(N'THROW 60061,',@Def);
 SET @r=CHARINDEX(REVERSE(N'IF EXISTS'),REVERSE(LEFT(@Def,@t-1)));
 SET @s=@t-@r-8;
 SET @e=CHARINDEX(N',1;',@Def,@t)+3;
 IF @r=0 OR @e<=3 OR @e-@s>2000 OR CHARINDEX(N'CONSUME_FROM_WIP',SUBSTRING(@Def,@s,@e-@s))=0
  OR CHARINDEX(N'THROW 60064',SUBSTRING(@Def,@s,@e-@s))>0
  THROW 65515,N'Không xác định được khối 60061.',1;
 SET @block=N'IF EXISTS /*M455A*/
    (
        SELECT 1 FROM inserted i
        WHERE i.EventType=''CONSUME_FROM_WIP''
          AND (SELECT SUM(CASE WHEN e.EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''DIRECT_ISSUE'') THEN e.Quantity
                               WHEN e.EventType IN(''CONSUME_FROM_WIP'',''NG_RETURN'',''DIRECT_RETURN'') THEN -e.Quantity ELSE 0 END)
               FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=i.HandlingUnitId)<0
    )
        THROW 60061,N''Số lượng tiêu hao vượt số còn lại của thùng tại WIP.'',1;';
 SET @New=STUFF(@Def,@s,@e-@s,@block);

 /* B: chèn nhánh "còn dư" ngay trước IF @Life='RESERVED' của CONSUMED. */
 SET @k=N'IF @Life=''RESERVED''';
 SET @t=CHARINDEX(N'M300-CONSUME-',@New);
 SET @r=CHARINDEX(REVERSE(@k),REVERSE(LEFT(@New,@t-1)));
 SET @s=@t-@r-DATALENGTH(@k)/2+1;
 IF @r=0 OR @t-@s>200 THROW 65516,N'Không xác định được nhánh lifecycle CONSUMED.',1;
 SET @block=N'IF @Life IN(''RESERVED'',''LEGACY_UNCLASSIFIED'') /*M455B*/
               AND (SELECT SUM(CASE WHEN e.EventType IN(''OPENING_WIP'',''ISSUE_TO_WIP'',''REPLACEMENT_ISSUE'',''DIRECT_ISSUE'') THEN e.Quantity
                                    WHEN e.EventType IN(''CONSUME_FROM_WIP'',''NG_RETURN'',''DIRECT_RETURN'') THEN -e.Quantity ELSE 0 END)
                    FROM MES.FVN_HandlingUnitMaterialEvent e WHERE e.HandlingUnitId=@Hu)>0
            BEGIN
                SET @Key=NULL; /* thùng còn dư: chưa CONSUMED */
            END
            ELSE ';
 SET @New=STUFF(@New,@s,0,@block);

 SET @i=CHARINDEX(N'CREATE',@New);
 WHILE @i>0
 BEGIN
  SET @next=LTRIM(REPLACE(REPLACE(REPLACE(SUBSTRING(@New,@i+6,40),NCHAR(13),N' '),NCHAR(10),N' '),NCHAR(9),N' '));
  IF @next LIKE N'TRIGGER%' BREAK;
  SET @i=CHARINDEX(N'CREATE',@New,@i+6);
 END;
 IF @i=0 THROW 65517,N'Không tìm thấy header trigger.',1;
 SET @New=STUFF(@New,@i,6,N'ALTER');

 IF OBJECT_ID(N'MES.FVN_ModuleBackup_455',N'U') IS NULL
  CREATE TABLE MES.FVN_ModuleBackup_455(ObjectName nvarchar(400) NOT NULL PRIMARY KEY,
   OriginalDefinition nvarchar(max) NOT NULL,PatchedDefinition nvarchar(max) NULL);
 /* sp_executesql để không phụ thuộc bảng đã có lúc biên dịch batch. */
 EXEC sys.sp_executesql N'DELETE MES.FVN_ModuleBackup_455; INSERT MES.FVN_ModuleBackup_455(ObjectName,OriginalDefinition) VALUES(@n,@d);',
  N'@n nvarchar(400),@d nvarchar(max)',@n=@Name,@d=@Def;
 EXEC sys.sp_executesql @New;
 SET @Def=OBJECT_DEFINITION(@Id);
 EXEC sys.sp_executesql N'UPDATE MES.FVN_ModuleBackup_455 SET PatchedDefinition=@d;',N'@d nvarchar(max)',@d=@Def;
 PRINT '455: da va trigger.';
END;

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='455')
 INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('455',N'Allow partial WIP consume');
COMMIT;
PRINT 'OK';
END TRY
BEGIN CATCH IF XACT_STATE()<>0 ROLLBACK; THROW; END CATCH;
GO
