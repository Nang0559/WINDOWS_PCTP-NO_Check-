/* 408 - Dong bo SQL voi tien to QR ma ung dung dang phat hanh.
   1. ufn_FVN_QrV3Check / QrV3Json: them FVN3CF| / FVN3CW|; cho dau cach va '/' trong PartNo/LotNo compact.
   2. Quet giao hang: nhan FVN3CF| / FVN3RF| (384 chi nhan 4 ky tu dau 'FVN|').
   3. Trigger lifecycle: chan in-chua-PRINTED ap dung ca FVN3* (truoc day chi loc LIKE 'FVN|%').
   Chu y: sau 408, HU compact/tham chieu CHUA co luot in PRINTED se bi chan xuat/giao/nhap.
   Chay TRUOC khi deploy ung dung, tren DB test truoc. CHUA DUOC CHAY THU.
   Rollback: Rollback/408_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
SET ANSI_PADDING ON; SET ANSI_WARNINGS ON; SET ARITHABORT ON; SET CONCAT_NULL_YIELDS_NULL ON; SET NUMERIC_ROUNDABORT OFF;
GO
IF DB_NAME()<>N'FVN_PCTP' THROW 68180,N'Migration 408 chi chay trong FVN_PCTP.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='407')
    THROW 68181,N'Can migration 407 truoc 408.',1;
/* So 406 tung bi dung cho hai file: kiem doi tuong thay vi chi tin so ledger. */
IF OBJECT_ID(N'MES.FVN_QrProcWiden406Backup',N'U') IS NULL
    THROW 68182,N'Chua chay 406_MES_FvnQr850RemainingAndHuUom.',1;
GO
IF OBJECT_ID(N'MES.FVN_Qr408Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_Qr408Backup
    (BackupId int IDENTITY(1,1) PRIMARY KEY,ObjectName nvarchar(300) NOT NULL,DefinitionBefore nvarchar(max) NOT NULL,
     ChangedAtUtc datetime2(3) NOT NULL DEFAULT SYSUTCDATETIME());
GO
BEGIN TRY
BEGIN TRANSACTION;

INSERT MES.FVN_Qr408Backup(ObjectName,DefinitionBefore)
SELECT v.n,OBJECT_DEFINITION(OBJECT_ID(v.n))
FROM (VALUES(N'MES.ufn_FVN_QrV3Check'),(N'MES.ufn_FVN_QrV3Json')) v(n);

EXEC sys.sp_executesql N'ALTER FUNCTION MES.ufn_FVN_QrV3Check(@Qr nvarchar(850),@LabelId varchar(36))
RETURNS bit
AS
BEGIN
    IF @Qr IS NULL OR LEN(@Qr)<5 OR LEN(@Qr)>850 RETURN 0;

    /* Tham chieu: FVN3R| / FVN3RF| / FVN3RW| + LabelId (405, 407). */
    IF LEFT(@Qr,6) COLLATE Latin1_General_BIN2=N''FVN3R|'' OR LEFT(@Qr,7) COLLATE Latin1_General_BIN2 IN(N''FVN3RF|'',N''FVN3RW|'')
    BEGIN
        DECLARE @RId nvarchar(850)=SUBSTRING(@Qr,CHARINDEX(N''|'',@Qr)+1,850);
        IF DATALENGTH(@RId) NOT IN(52,72) RETURN 0;
        IF PATINDEX(N''%[^A-Za-z0-9]%'',REPLACE(@RId,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0 RETURN 0;
        IF @LabelId IS NOT NULL AND @RId COLLATE Latin1_General_100_BIN2<>CONVERT(nvarchar(36),@LabelId) COLLATE Latin1_General_100_BIN2 RETURN 0;
        RETURN 1;
    END;

    /* Compact mot LOT: FVN3C| / FVN3CF| / FVN3CW|. PartNo va LotNo duoc co dau cach va ''/'' (nhu FvnLabelCodec). */
    IF LEFT(@Qr,6) COLLATE Latin1_General_BIN2=N''FVN3C|'' OR LEFT(@Qr,7) COLLATE Latin1_General_BIN2 IN(N''FVN3CF|'',N''FVN3CW|'')
    BEGIN
        DECLARE @S int=CHARINDEX(N''|'',@Qr)+1;
        DECLARE @D1 int=CHARINDEX(N''|'',@Qr,@S),@D2 int,@D3 int,@D4 int,@D5 int,
                @CLabel nvarchar(850),@Site nvarchar(850),@Part nvarchar(850),@Lot nvarchar(850),
                @QtyText nvarchar(850),@Uom nvarchar(850),@Qty decimal(19,4),@Dot int;
        IF @D1<=@S RETURN 0;
        SET @D2=CHARINDEX(N''|'',@Qr,@D1+1); IF @D2<=@D1+1 RETURN 0;
        SET @D3=CHARINDEX(N''|'',@Qr,@D2+1); IF @D3<=@D2+1 RETURN 0;
        SET @D4=CHARINDEX(N''|'',@Qr,@D3+1); IF @D4<=@D3+1 RETURN 0;
        SET @D5=CHARINDEX(N''|'',@Qr,@D4+1); IF @D5<=@D4+1 OR @D5>=LEN(@Qr) RETURN 0;
        SET @CLabel=SUBSTRING(@Qr,@S,@D1-@S); SET @Site=SUBSTRING(@Qr,@D1+1,@D2-@D1-1);
        SET @Part=SUBSTRING(@Qr,@D2+1,@D3-@D2-1); SET @Lot=SUBSTRING(@Qr,@D3+1,@D4-@D3-1);
        SET @QtyText=SUBSTRING(@Qr,@D4+1,@D5-@D4-1); SET @Uom=SUBSTRING(@Qr,@D5+1,850);
        IF CHARINDEX(N''|'',@Uom)>0 OR DATALENGTH(@CLabel) NOT IN(52,72) OR DATALENGTH(@Site)>32
           OR DATALENGTH(@Part)>120 OR DATALENGTH(@Lot)>240 OR DATALENGTH(@QtyText)>40 OR DATALENGTH(@Uom)>32 RETURN 0;
        IF LEFT(@Part,1)=N'' '' OR RIGHT(@Part,1)=N'' '' OR LEFT(@Lot,1)=N'' '' OR RIGHT(@Lot,1)=N'' '' RETURN 0;
        IF PATINDEX(N''%[^A-Za-z0-9._]%'',REPLACE(@CLabel,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N''%[^A-Za-z0-9._]%'',REPLACE(@Site,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N''%[^A-Za-z0-9._ /]%'',REPLACE(@Part,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N''%[^A-Za-z0-9._ /]%'',REPLACE(@Lot,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N''%[^0-9.]%'',@QtyText COLLATE Latin1_General_100_BIN2)>0
         OR PATINDEX(N''%[^A-Za-z0-9._]%'',REPLACE(@Uom,N''-'',N'''') COLLATE Latin1_General_100_BIN2)>0 RETURN 0;
        SET @Dot=CHARINDEX(N''.'',@QtyText);
        IF @Dot=1 OR RIGHT(@QtyText,1)=N''.'' OR LEN(@QtyText)-LEN(REPLACE(@QtyText,N''.'',N''''))>1 RETURN 0;
        IF @Dot>0 AND LEN(@QtyText)-@Dot>4 RETURN 0;
        IF (@Dot=0 AND LEN(@QtyText)>1 AND LEFT(@QtyText,1)=N''0'')
         OR (@Dot>2 AND LEFT(@QtyText,1)=N''0'')
         OR (@Dot>0 AND RIGHT(@QtyText,1)=N''0'') RETURN 0;
        SET @Qty=TRY_CONVERT(decimal(19,4),@QtyText);
        IF @Qty IS NULL OR @Qty<=0 OR @Qty>9999999999 RETURN 0;
        IF @LabelId IS NOT NULL AND @CLabel COLLATE Latin1_General_100_BIN2<>CONVERT(nvarchar(36),@LabelId) COLLATE Latin1_General_100_BIN2 RETURN 0;
        RETURN 1;
    END;

    /* JSON FVN| (giu nguyen 400). */
    IF LEFT(@Qr,4) COLLATE Latin1_General_BIN2<>N''FVN|'' RETURN 0;
    DECLARE @BodyN nvarchar(850)=SUBSTRING(@Qr,5,850);
    IF PATINDEX(N''%[^A-Za-z0-9_-]%'',@BodyN COLLATE Latin1_General_BIN2)>0 RETURN 0;
    IF LEN(@BodyN)%4=1 RETURN 0;
    DECLARE @B64 varchar(900)=REPLACE(REPLACE(CONVERT(varchar(850),@BodyN),''-'',''+''),''_'',''/'');
    SET @B64=@B64+REPLICATE(''='',(4-LEN(@B64)%4)%4);
    DECLARE @Bin varbinary(max)=CAST(N'''' AS xml).value(''xs:base64Binary(sql:variable("@B64"))'',''varbinary(max)'');
    DECLARE @Json varchar(max)=CONVERT(varchar(max),@Bin),
            @Head varchar(80)=''{"schema":"FVN","version":3,"labelId":"'';
    IF LEFT(@Json,LEN(@Head)) COLLATE Latin1_General_BIN2<>@Head COLLATE Latin1_General_BIN2 RETURN 0;
    IF CHARINDEX(''"contents":[{'',@Json)=0 RETURN 0;
    IF @LabelId IS NOT NULL AND SUBSTRING(@Json,LEN(@Head)+1,LEN(@LabelId)+1) COLLATE Latin1_General_BIN2<>(@LabelId+''"'') COLLATE Latin1_General_BIN2 RETURN 0;
    RETURN 1;
END;';

EXEC sys.sp_executesql N'ALTER FUNCTION MES.ufn_FVN_QrV3Json(@Qr nvarchar(850))
RETURNS varchar(max)
AS
BEGIN
    IF @Qr IS NULL OR MES.ufn_FVN_QrV3Check(@Qr,NULL)=0 RETURN NULL;
    /* Tem tham chieu khong mang noi dung. */
    IF LEFT(@Qr,5) COLLATE Latin1_General_BIN2=N''FVN3R'' RETURN NULL;
    IF LEFT(@Qr,5) COLLATE Latin1_General_BIN2=N''FVN3C''
    BEGIN
        DECLARE @Category varchar(12)=CASE SUBSTRING(@Qr,6,1) WHEN N''F'' THEN ''FG'' WHEN N''W'' THEN ''WIP'' ELSE ''COMPONENT'' END;
        DECLARE @S int=CHARINDEX(N''|'',@Qr)+1;
        DECLARE @D1 int=CHARINDEX(N''|'',@Qr,@S),@D2 int,@D3 int,@D4 int,@D5 int;
        SET @D2=CHARINDEX(N''|'',@Qr,@D1+1); SET @D3=CHARINDEX(N''|'',@Qr,@D2+1);
        SET @D4=CHARINDEX(N''|'',@Qr,@D3+1); SET @D5=CHARINDEX(N''|'',@Qr,@D4+1);
        RETURN ''{"schema":"FVN","version":3,"labelId":"''+CONVERT(varchar(36),SUBSTRING(@Qr,@S,@D1-@S))
            +''","labelCategory":"''+@Category
            +''","labelType":"CARTON","partNo":"''+CONVERT(varchar(60),SUBSTRING(@Qr,@D2+1,@D3-@D2-1))
            +''","site":"''+CONVERT(varchar(16),SUBSTRING(@Qr,@D1+1,@D2-@D1-1))
            +''","contents":[{"lotNo":"''+CONVERT(varchar(120),SUBSTRING(@Qr,@D3+1,@D4-@D3-1))
            +''","quantity":''+CONVERT(varchar(20),SUBSTRING(@Qr,@D4+1,@D5-@D4-1))
            +'',"uom":"''+CONVERT(varchar(16),SUBSTRING(@Qr,@D5+1,850))+''"}]}'';
    END;
    DECLARE @B64 varchar(900)=REPLACE(REPLACE(CONVERT(varchar(850),SUBSTRING(@Qr,5,850)),''-'',''+''),''_'',''/'');
    SET @B64=@B64+REPLICATE(''='',(4-LEN(@B64)%4)%4);
    DECLARE @Bin varbinary(max)=CAST(N'''' AS xml).value(''xs:base64Binary(sql:variable("@B64"))'',''varbinary(max)'');
    DECLARE @Doc varchar(max)=CONVERT(varchar(max),@Bin);
    IF ISJSON(@Doc)<>1 RETURN NULL;
    RETURN @Doc;
END;';

/* ---------- Quet giao hang + trigger lifecycle: va dung chuoi, khong khop thi dung ---------- */
DECLARE @Fix TABLE(ObjName nvarchar(300),OldText nvarchar(300),NewText nvarchar(400));
INSERT @Fix VALUES
 (N'MES.usp_FVN_Delivery_ScanAndAllocate',
  N'LEFT(@QrPayload,4) COLLATE Latin1_General_BIN2=N''FVN|''',
  N'LEFT(@QrPayload,4) COLLATE Latin1_General_BIN2 IN(N''FVN|'',N''FVN3'')'),
 (N'MES.usp_FVN_Delivery_ScanMultiLotHandlingUnit',
  N'LEFT(@QrPayload,4) COLLATE Latin1_General_BIN2<>N''FVN|''',
  N'LEFT(@QrPayload,4) COLLATE Latin1_General_BIN2 NOT IN(N''FVN|'',N''FVN3'')'),
 (N'MES.tr_FVN_HandlingUnitMaterialEvent_Lifecycle',N'h.QrPayload LIKE N''FVN|%''',N'(h.QrPayload LIKE N''FVN|%'' OR h.QrPayload LIKE N''FVN3%'')'),
 (N'MES.tr_FVN_DeliveryAllocation_HULifecycle',N'h.QrPayload LIKE N''FVN|%''',N'(h.QrPayload LIKE N''FVN|%'' OR h.QrPayload LIKE N''FVN3%'')'),
 (N'MES.tr_FVN_ProductionOutputReceipt_HULifecycle',N'h.QrPayload LIKE N''FVN|%''',N'(h.QrPayload LIKE N''FVN|%'' OR h.QrPayload LIKE N''FVN3%'')');

DECLARE @Obj nvarchar(300),@Old nvarchar(300),@New nvarchar(400),@Def nvarchar(max),@Up nvarchar(max),
        @P int,@Q int,@Found int,@Msg nvarchar(600);
DECLARE c CURSOR LOCAL FAST_FORWARD FOR SELECT ObjName,OldText,NewText FROM @Fix;
OPEN c; FETCH NEXT FROM c INTO @Obj,@Old,@New;
WHILE @@FETCH_STATUS=0
BEGIN
    SET @Def=OBJECT_DEFINITION(OBJECT_ID(@Obj));
    IF @Def IS NULL BEGIN SET @Msg=CONCAT(N'408: thieu ',@Obj); THROW 68184,@Msg,1; END;
    IF CHARINDEX(@New,@Def)=0
    BEGIN
        IF CHARINDEX(@Old,@Def)=0 BEGIN SET @Msg=CONCAT(N'408: ',@Obj,N' khong khop doan can va: ',@Old); THROW 68185,@Msg,1; END;
        INSERT MES.FVN_Qr408Backup(ObjectName,DefinitionBefore) VALUES(@Obj,@Def);
        SET @Def=REPLACE(@Def,@Old,@New);
        SET @Up=UPPER(@Def); SET @P=1; SET @Found=0;
        WHILE @Found=0
        BEGIN
            SET @P=CHARINDEX(N'CREATE',@Up,@P);
            IF @P=0 BREAK;
            SET @Q=@P+6;
            WHILE SUBSTRING(@Up,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
            IF SUBSTRING(@Up,@Q,4)=N'PROC' OR SUBSTRING(@Up,@Q,7)=N'TRIGGER' SET @Found=@P;
            ELSE SET @P+=6;
        END;
        IF @Found=0 BEGIN SET @Msg=CONCAT(N'408: khong tim thay CREATE trong ',@Obj); THROW 68186,@Msg,1; END;
        SET @Def=STUFF(@Def,@Found,6,N'ALTER');
        EXEC sys.sp_executesql @Def;
    END;
    FETCH NEXT FROM c INTO @Obj,@Old,@New;
END;
CLOSE c; DEALLOCATE c;

/* ---------- Tu kiem ---------- */
DECLARE @Id varchar(36)='3f2504e0-4f89-11d3-9a0c-0305e82c3301';
DECLARE @T nvarchar(200)=N'|3f2504e0-4f89-11d3-9a0c-0305e82c3301|HN|A 1|L/1|5|PCS';
IF MES.ufn_FVN_QrV3Check(N'FVN3C'+@T,@Id)<>1 OR MES.ufn_FVN_QrV3Check(N'FVN3CF'+@T,@Id)<>1
 OR MES.ufn_FVN_QrV3Check(N'FVN3CW'+@T,@Id)<>1 OR MES.ufn_FVN_QrV3Check(N'FVN3CX'+@T,@Id)<>0
 OR MES.ufn_FVN_QrV3Check(N'FVN3R|'+CONVERT(nvarchar(36),@Id),@Id)<>1
 OR MES.ufn_FVN_QrV3Check(N'FVN3RF|'+CONVERT(nvarchar(36),@Id),@Id)<>1
 OR ISNULL(JSON_VALUE(MES.ufn_FVN_QrV3Json(N'FVN3CF'+@T),'$.labelCategory'),'')<>'FG'
 OR ISNULL(JSON_VALUE(MES.ufn_FVN_QrV3Json(N'FVN3C'+@T),'$.labelCategory'),'')<>'COMPONENT'
    THROW 68187,N'408: self-test QR that bai.',1;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='408')
    INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('408',N'FG/WIP compact QR; delivery scan and lifecycle gates');

COMMIT TRANSACTION;
END TRY
BEGIN CATCH
    IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
    THROW;
END CATCH;
GO
