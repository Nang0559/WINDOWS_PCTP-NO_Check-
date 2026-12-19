/* 376 - Cổng cutover QR FVN v3 phía SQL (UNIFIED_LABEL_STANDARD.md §4, §13 #19, §14 bước 7).
   BỐI CẢNH: 374 cấp LabelId, 375 nới cột lên 850 ký tự. Các writer 031..371 vẫn ghi QR cũ (FVN1| / FVN-HU: / FVNFG| / FVNWIP|).
   Migration này KHÔNG sửa writer nào và KHÔNG đổi dữ liệu. Nó thêm một công tắc cưỡng chế, mặc định TẮT, để cutover diễn ra một lần:
   1. MES.FVN_QrCutoverState (một dòng): EnforceV3Only bit, mặc định 0.
   2. MES.ufn_FVN_QrV3Check(@Qr,@LabelId): kiểm hình dạng "FVN|"+Base64URL(JSON không padding), JSON bắt đầu đúng
      {"schema":"FVN","version":3,"labelId":"<@LabelId>"...,"contents":[{...  (thứ tự trường do FvnLabelCodec.Encode ghi).
      SQL chỉ KIỂM, không dựng QR (QR do C# FvnLabelIssuer dựng).
   3. MES.tr_FVN_HandlingUnit_QrV3Only: khi EnforceV3Only=1, mọi INSERT / đổi QrPayload trên MES.FVN_HandlingUnit phải có LabelId
      (đã cấp qua usp_FVN_Label_Allocate) và QrPayload là QR v3 mang đúng LabelId đó; vi phạm => THROW 66310. Khi =0: không làm gì.
      HỆ QUẢ: writer SQL cũ sẽ THROW cho tới khi được viết lại thành "C# cấp LabelId + dựng QR v3, truyền vào cùng câu INSERT".
   4. MES.usp_FVN_QrCutover_Readiness: chỉ đọc; đếm HU theo loại QR, HU thiếu LabelId, và liệt kê module SQL còn literal QR cũ
      (danh sách việc cho các đợt viết lại writer/reader).
   5. MES.usp_FVN_QrCutover_SetEnforcement(@Enforce,@ActorCode,@AcknowledgeLegacyModules): BẬT chỉ khi không còn HU mang QR cũ
      (không có mapping QR cũ; dữ liệu test phải được reset, xem FVN_PCTP_Golive_Reset) và, nếu còn module literal cũ, phải xác nhận rõ.
   QUY TRÌNH: chạy 376 (tắt) -> Readiness -> viết lại writer/reader -> reset dữ liệu test -> SetEnforcement(1).
   SQL Server 2016 RTM, không CREATE OR ALTER, chạy lại được. Yêu cầu 375. Rollback: Rollback/376_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 66300,N'Migration 376 chỉ chạy trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='375')
    THROW 66301,N'Cần migration 375 trước 376.',1;
IF OBJECT_ID(N'MES.FVN_HandlingUnit',N'U') IS NULL OR COL_LENGTH(N'MES.FVN_HandlingUnit',N'LabelId') IS NULL
    THROW 66302,N'Thiếu MES.FVN_HandlingUnit.LabelId (migration 374).',1;
GO

/* ---------- 1. Trạng thái cutover ---------- */
IF OBJECT_ID(N'MES.FVN_QrCutoverState',N'U') IS NULL
    CREATE TABLE MES.FVN_QrCutoverState
    (
        StateId tinyint NOT NULL CONSTRAINT PK_FVN_QrCutoverState PRIMARY KEY CONSTRAINT CK_FVN_QrCutoverState_One CHECK(StateId=1),
        EnforceV3Only bit NOT NULL CONSTRAINT DF_FVN_QrCutoverState_Enforce DEFAULT(0),
        ChangedAtUtc datetime2(0) NOT NULL CONSTRAINT DF_FVN_QrCutoverState_At DEFAULT(SYSUTCDATETIME()),
        ChangedBy nvarchar(128) NULL
    );
GO
IF NOT EXISTS(SELECT 1 FROM MES.FVN_QrCutoverState)
    INSERT MES.FVN_QrCutoverState(StateId,EnforceV3Only,ChangedBy) VALUES(1,0,N'migration 376');
GO

/* ---------- 2. Kiểm hình dạng QR v3 ---------- */
IF OBJECT_ID(N'MES.ufn_FVN_QrV3Check',N'FN') IS NULL
    EXEC(N'CREATE FUNCTION MES.ufn_FVN_QrV3Check(@Qr nvarchar(850),@LabelId varchar(36)) RETURNS bit AS BEGIN RETURN 0; END;');
GO
ALTER FUNCTION MES.ufn_FVN_QrV3Check(@Qr nvarchar(850),@LabelId varchar(36))
RETURNS bit
AS
BEGIN
    IF @Qr IS NULL OR LEN(@Qr)<5 OR LEN(@Qr)>850 RETURN 0;                       /* 850 = FvnLabelCodec.MaxQrLength */
    IF LEFT(@Qr,4) COLLATE Latin1_General_BIN2<>N'FVN|' RETURN 0;
    DECLARE @BodyN nvarchar(850)=SUBSTRING(@Qr,5,850);
    IF PATINDEX(N'%[^A-Za-z0-9_-]%',@BodyN COLLATE Latin1_General_BIN2)>0 RETURN 0;  /* Base64URL, không padding, không khoảng trắng */
    IF LEN(@BodyN)%4=1 RETURN 0;
    DECLARE @B64 varchar(900)=REPLACE(REPLACE(CONVERT(varchar(850),@BodyN),'-','+'),'_','/');
    SET @B64=@B64+REPLICATE('=',(4-LEN(@B64)%4)%4);
    DECLARE @Bin varbinary(max)=CAST(N'' AS xml).value('xs:base64Binary(sql:variable("@B64"))','varbinary(max)');
    DECLARE @Json varchar(max)=CONVERT(varchar(max),@Bin);
    DECLARE @Head varchar(80)='{"schema":"FVN","version":3,"labelId":"';
    IF LEFT(@Json,LEN(@Head)) COLLATE Latin1_General_BIN2<>@Head COLLATE Latin1_General_BIN2 RETURN 0;
    IF CHARINDEX('"contents":[{',@Json)=0 RETURN 0;
    IF @LabelId IS NOT NULL
       AND SUBSTRING(@Json,LEN(@Head)+1,LEN(@LabelId)+1) COLLATE Latin1_General_BIN2<>(@LabelId+'"') COLLATE Latin1_General_BIN2
        RETURN 0;
    RETURN 1;
END;
GO

/* ---------- 3. Trigger cưỡng chế (chỉ tác dụng khi EnforceV3Only=1) ---------- */
IF OBJECT_ID(N'MES.tr_FVN_HandlingUnit_QrV3Only',N'TR') IS NULL
    EXEC(N'CREATE TRIGGER MES.tr_FVN_HandlingUnit_QrV3Only ON MES.FVN_HandlingUnit AFTER INSERT,UPDATE AS RETURN;');
GO
ALTER TRIGGER MES.tr_FVN_HandlingUnit_QrV3Only ON MES.FVN_HandlingUnit AFTER INSERT,UPDATE
AS
BEGIN
    SET NOCOUNT ON;
    IF NOT UPDATE(QrPayload) RETURN;
    IF NOT EXISTS(SELECT 1 FROM MES.FVN_QrCutoverState WHERE StateId=1 AND EnforceV3Only=1) RETURN;
    IF EXISTS(SELECT 1 FROM inserted i
              WHERE NOT EXISTS(SELECT 1 FROM deleted d WHERE d.HandlingUnitId=i.HandlingUnitId AND d.QrPayload=i.QrPayload)
                AND (i.LabelId IS NULL OR MES.ufn_FVN_QrV3Check(i.QrPayload,i.LabelId)=0))
        THROW 66310,N'QR FVN v3 bắt buộc: HU phải có LabelId (usp_FVN_Label_Allocate) và QrPayload dạng FVN|Base64URL mang đúng LabelId đó. Writer SQL cũ phải để C# FvnLabelIssuer dựng QR (UNIFIED_LABEL_STANDARD §4, §14).',1;
END;
GO

/* ---------- 4. Readiness (chỉ đọc) ---------- */
IF OBJECT_ID(N'MES.usp_FVN_QrCutover_Readiness',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_QrCutover_Readiness AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_QrCutover_Readiness
AS
BEGIN
    SET NOCOUNT ON;
    SELECT EnforceV3Only,ChangedAtUtc,ChangedBy FROM MES.FVN_QrCutoverState WHERE StateId=1;

    SELECT CASE WHEN LEFT(QrPayload,4) COLLATE Latin1_General_BIN2=N'FVN|' THEN N'FVN| (v3 hoặc lot|stt chưa hợp lệ)'
                WHEN QrPayload LIKE N'FVN-HU:%' THEN N'LEGACY FVN-HU:'
                WHEN QrPayload LIKE N'FVN1|%' THEN N'LEGACY FVN1|'
                WHEN QrPayload LIKE N'FVNFG|%' THEN N'LEGACY FVNFG|'
                WHEN QrPayload LIKE N'FVNWIP|%' THEN N'LEGACY FVNWIP|'
                ELSE N'OTHER' END AS QrFamily,
           COUNT_BIG(*) AS HuCount,
           SUM(CASE WHEN LabelId IS NULL THEN 1 ELSE 0 END) AS WithoutLabelId,
           SUM(CASE WHEN MES.ufn_FVN_QrV3Check(QrPayload,LabelId)=1 THEN 1 ELSE 0 END) AS ValidV3
    FROM MES.FVN_HandlingUnit
    GROUP BY CASE WHEN LEFT(QrPayload,4) COLLATE Latin1_General_BIN2=N'FVN|' THEN N'FVN| (v3 hoặc lot|stt chưa hợp lệ)'
                  WHEN QrPayload LIKE N'FVN-HU:%' THEN N'LEGACY FVN-HU:'
                  WHEN QrPayload LIKE N'FVN1|%' THEN N'LEGACY FVN1|'
                  WHEN QrPayload LIKE N'FVNFG|%' THEN N'LEGACY FVNFG|'
                  WHEN QrPayload LIKE N'FVNWIP|%' THEN N'LEGACY FVNWIP|'
                  ELSE N'OTHER' END;

    SELECT SCHEMA_NAME(o.schema_id)+N'.'+o.name AS ModuleName,o.type_desc AS ModuleType,
           CASE WHEN m.definition LIKE N'%FVN-HU:%' THEN 1 ELSE 0 END AS HasFvnHu,
           CASE WHEN m.definition LIKE N'%FVN1|%' THEN 1 ELSE 0 END AS HasFvn1,
           CASE WHEN m.definition LIKE N'%FVNFG|%' THEN 1 ELSE 0 END AS HasFvnFg,
           CASE WHEN m.definition LIKE N'%FVNWIP|%' THEN 1 ELSE 0 END AS HasFvnWip,
           CASE WHEN m.definition LIKE N'%ufn_FVN_BuildTemQr%' THEN 1 ELSE 0 END AS CallsBuildTemQr
    FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
    WHERE o.is_ms_shipped=0
      AND o.name NOT IN (N'usp_FVN_QrCutover_Readiness',N'usp_FVN_QrCutover_SetEnforcement',N'ufn_FVN_QrV3Check',N'tr_FVN_HandlingUnit_QrV3Only')
      AND (m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNFG|%'
           OR m.definition LIKE N'%FVNWIP|%' OR m.definition LIKE N'%ufn_FVN_BuildTemQr%')
    ORDER BY ModuleName;
END;
GO

/* ---------- 5. Bật / tắt cưỡng chế ---------- */
IF OBJECT_ID(N'MES.usp_FVN_QrCutover_SetEnforcement',N'P') IS NULL EXEC(N'CREATE PROCEDURE MES.usp_FVN_QrCutover_SetEnforcement AS RETURN 0;');
GO
ALTER PROCEDURE MES.usp_FVN_QrCutover_SetEnforcement
    @Enforce bit, @ActorCode nvarchar(128), @AcknowledgeLegacyModules bit=0
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @Enforce IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)),N'') IS NULL
        THROW 66320,N'Cần @Enforce và @ActorCode.',1;
    IF @Enforce=1
    BEGIN
        DECLARE @LegacyHu bigint=(SELECT COUNT_BIG(*) FROM MES.FVN_HandlingUnit WHERE MES.ufn_FVN_QrV3Check(QrPayload,LabelId)=0);
        IF @LegacyHu>0
            THROW 66321,N'Còn HU chưa có QR v3 hợp lệ (QR cũ hoặc thiếu LabelId). Không có mapping QR cũ: reset dữ liệu test (FVN_PCTP_Golive_Reset) hoặc xử lý rồi chạy lại Readiness.',1;
        DECLARE @LegacyModules int=(SELECT COUNT(*) FROM sys.sql_modules m JOIN sys.objects o ON o.object_id=m.object_id
            WHERE o.is_ms_shipped=0 AND o.name NOT IN (N'usp_FVN_QrCutover_Readiness',N'usp_FVN_QrCutover_SetEnforcement',N'ufn_FVN_QrV3Check',N'tr_FVN_HandlingUnit_QrV3Only')
              AND (m.definition LIKE N'%FVN-HU:%' OR m.definition LIKE N'%FVN1|%' OR m.definition LIKE N'%FVNFG|%' OR m.definition LIKE N'%FVNWIP|%'));
        IF @LegacyModules>0 AND ISNULL(@AcknowledgeLegacyModules,0)=0
            THROW 66322,N'Còn module SQL chứa literal QR cũ (xem usp_FVN_QrCutover_Readiness). Viết lại chúng, hoặc truyền @AcknowledgeLegacyModules=1 khi chấp nhận writer cũ sẽ THROW 66310.',1;
    END;
    UPDATE MES.FVN_QrCutoverState SET EnforceV3Only=@Enforce,ChangedAtUtc=SYSUTCDATETIME(),ChangedBy=@ActorCode WHERE StateId=1;
    SELECT EnforceV3Only,ChangedAtUtc,ChangedBy FROM MES.FVN_QrCutoverState WHERE StateId=1;
END;
GO

IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='376')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('376',N'FVN QR v3 cutover gate (enforcement switch default OFF)');
GO
SELECT MigrationVersion,MigrationName FROM MES.FVN_SchemaMigration WHERE MigrationVersion='376';
GO
