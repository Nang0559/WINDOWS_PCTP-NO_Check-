/* 430 - H-02 SlotLot trim fail-closed. CHƯA CHẠY trên SQL Server: chạy trên bản sao trước. Chạy khi đã DỪNG quét/xác nhận giao hàng.
   SSMS (F5) hoặc: sqlcmd -b -I -f 65001. Rollback: Rollback/430_ROLLBACK.sql */
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON; SET ANSI_WARNINGS ON; SET ANSI_PADDING ON; SET CONCAT_NULL_YIELDS_NULL ON;
GO
IF OBJECT_ID('tempdb..#FvnGuard') IS NOT NULL DROP PROCEDURE #FvnGuard;
GO
/* Fail-closed. Mặc định là server đích thật. Ở bản sao, đặt trước trong CÙNG session:
   EXEC sys.sp_set_session_context N'FVN_TARGET_IP',N'<ip bản sao>';
   EXEC sys.sp_set_session_context N'FVN_TARGET_PORT',<port>;
   EXEC sys.sp_set_session_context N'FVN_TARGET_DB',N'<tên DB bản sao>'; */
CREATE PROCEDURE #FvnGuard AS
BEGIN
    DECLARE @Ip nvarchar(48)=CONVERT(nvarchar(48),CONNECTIONPROPERTY('local_net_address')),
            @Port int=CONVERT(int,CONNECTIONPROPERTY('local_tcp_port')),
            @XIp nvarchar(48)=ISNULL(CONVERT(nvarchar(48),SESSION_CONTEXT(N'FVN_TARGET_IP')),N'192.168.200.14'),
            @XPort int=ISNULL(CONVERT(int,SESSION_CONTEXT(N'FVN_TARGET_PORT')),63650),
            @XDb sysname=ISNULL(CONVERT(sysname,SESSION_CONTEXT(N'FVN_TARGET_DB')),N'FVN_PCTP'),
            @Msg nvarchar(400);
    /* port > 32767 có thể trả về số âm (63650 -> -1886) */
    IF @Port<0 SET @Port=@Port+65536;
    IF @Ip IS NULL OR @Port IS NULL OR @Ip<>@XIp OR @Port<>@XPort OR DB_NAME()<>@XDb
    BEGIN
        SET @Msg=CONCAT(N'Sai đích: ip=',ISNULL(@Ip,N'NULL'),N', port=',ISNULL(CONVERT(nvarchar(12),@Port),N'NULL'),N', db=',DB_NAME(),N'. Kết nối bằng TCP.');
        THROW 68900,@Msg,1;
    END;
END;
GO
IF OBJECT_ID('tempdb..#FvnReplace') IS NOT NULL DROP PROCEDURE #FvnReplace;
IF OBJECT_ID('tempdb..#FvnExpect') IS NOT NULL DROP PROCEDURE #FvnExpect;
IF OBJECT_ID('tempdb..#FvnBackup') IS NOT NULL DROP PROCEDURE #FvnBackup;
IF OBJECT_ID('tempdb..#FvnSeal') IS NOT NULL DROP PROCEDURE #FvnSeal;
GO
/* Thay đoạn text, số lần khớp phải đúng @N */
CREATE PROCEDURE #FvnReplace @Name nvarchar(400),@Old nvarchar(max),@New nvarchar(max),@N int AS
BEGIN
    DECLARE @Def nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@P int,@Q int,@Msg nvarchar(2048);
    IF @Def IS NULL OR (DATALENGTH(@Def)-DATALENGTH(REPLACE(@Def,@Old,N'')))/DATALENGTH(@Old)<>@N
    BEGIN SET @Msg=LEFT(CONCAT(N'Anchor mismatch trong ',@Name,N': ',@Old),2000); THROW 68901,@Msg,1; END;
    SET @Def=REPLACE(@Def,@Old,@New);
    SET @P=CHARINDEX(N'CREATE',@Def);
    WHILE @P>0
    BEGIN
        SET @Q=@P+6;
        WHILE SUBSTRING(@Def,@Q,1) IN(N' ',NCHAR(9),NCHAR(10),NCHAR(13)) SET @Q+=1;
        IF SUBSTRING(@Def,@Q,4)=N'PROC' OR SUBSTRING(@Def,@Q,7)=N'TRIGGER' OR SUBSTRING(@Def,@Q,4)=N'VIEW' BREAK;
        SET @P=CHARINDEX(N'CREATE',@Def,@P+6);
    END;
    IF @P=0 THROW 68902,N'Không tìm thấy header CREATE.',1;
    SET @Def=STUFF(@Def,@P,6,N'ALTER');
    EXEC sys.sp_executesql @Def;
END;
GO
/* Định nghĩa đang chạy phải trùng bản mong đợi (bỏ qua khoảng trắng và CREATE/ALTER) */
CREATE PROCEDURE #FvnExpect @Name nvarchar(400),@Expected nvarchar(max) AS
BEGIN
    DECLARE @D nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(@Name)),@E nvarchar(max)=@Expected,@K sysname=OBJECT_NAME(OBJECT_ID(@Name)),@Msg nvarchar(2048);
    SET @D=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@D,CHAR(13),N''),CHAR(10),N''),CHAR(9),N''),N' ',N''),N'CREATE',N''),N'ALTER',N''); SET @E=REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(@E,CHAR(13),N''),CHAR(10),N''),CHAR(9),N''),N' ',N''),N'CREATE',N''),N'ALTER',N'');
    SET @D=SUBSTRING(@D,NULLIF(CHARINDEX(@K,@D),0),2147483647); SET @E=SUBSTRING(@E,NULLIF(CHARINDEX(@K,@E),0),2147483647);
    IF @D IS NULL OR @E IS NULL OR DATALENGTH(@D)<>DATALENGTH(@E) OR @D<>@E
    BEGIN SET @Msg=CONCAT(N'Định nghĩa ',@Name,N' khác bản mong đợi (đã bị sửa sau đó, ví dụ 426?). Dừng, so sánh thủ công.'); THROW 68903,@Msg,1; END;
END;
GO
CREATE PROCEDURE #FvnBackup @Ver varchar(10),@Name nvarchar(400) AS
BEGIN
    IF OBJECT_DEFINITION(OBJECT_ID(@Name)) IS NULL THROW 68904,N'Thiếu đối tượng cần backup.',1;
    INSERT MES.FVN_FixLo3Backup(MigrationVersion,ObjectName,DefinitionBefore)
    VALUES(@Ver,@Name,OBJECT_DEFINITION(OBJECT_ID(@Name)));
END;
GO
CREATE PROCEDURE #FvnSeal @Ver varchar(10) AS
    UPDATE MES.FVN_FixLo3Backup SET DefinitionAfter=OBJECT_DEFINITION(OBJECT_ID(ObjectName)) WHERE MigrationVersion=@Ver;
GO
/* Toàn bộ guard + thay đổi nằm trong MỘT batch: guard fail thì không có gì chạy tiếp. */
EXEC #FvnGuard;
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='416') THROW 68910,N'Cần migration 416.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='430' AND MigrationName<>N'H-02 SlotLot trim fail-closed') THROW 68912,N'Số 430 đã dùng cho việc khác.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='430') THROW 68911,N'430 đã có trong ledger, không chạy lại.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_FixLo3Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_FixLo3Backup(MigrationVersion varchar(10) NOT NULL,ObjectName nvarchar(400) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,DefinitionAfter nvarchar(max) NULL);
EXEC #FvnBackup '430',N'dbo.usp_FVN_SlotLot_TrimAfterDelivery';
EXEC #FvnExpect N'dbo.usp_FVN_SlotLot_TrimAfterDelivery',N'CREATE PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N''Must run inside the confirm transaction.'',1;
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));
    ;WITH k AS
    (   /* H-01: chi cac Slot that su bi phien nay ISSUE */
        SELECT SiteCode,PartNo,MaterialLotId,FromSlotId AS SlotId,SUM(CONVERT(decimal(19,6),Quantity)) AS Issued
        FROM MES.FVN_InventoryTransaction
        WHERE ReferenceType=''DELIVERY'' AND ReferenceNo=CONVERT(nvarchar(36),@DeliverySessionId)
          AND MovementType=''ISSUE'' AND FromSlotId>0
        GROUP BY SiteCode,PartNo,MaterialLotId,FromSlotId
    ), r AS
    (
        SELECT sl.SlotLotId,sl.SiteCode,sl.SlotId,sl.ItemCode,sl.MaterialLotId,sl.ImportDate,
               CONVERT(decimal(19,6),sl.Quantity) AS Qty,k.Issued,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                JOIN MES.FVN_DeliveryScan c ON c.DeliveryScanId=a.DeliveryScanId
                                WHERE a.DeliverySessionId=@DeliverySessionId AND a.MaterialLotId=sl.MaterialLotId
                                  AND c.QrPayload=sl.QrData) THEN 0 ELSE 1 END AS ScanRank /* H-02 */
        FROM k
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
        WHERE sl.PhieuStatus=0 AND sl.Quantity>0 /* H-02 */
    ), s AS
    (
        SELECT r.SlotLotId,r.Qty,r.Issued,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId
                   ORDER BY r.ScanRank,r.ImportDate,r.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b
                        WHERE b.SiteCode=r.SiteCode AND b.PartNo=r.ItemCode AND b.MaterialLotId=r.MaterialLotId
                          AND b.SlotId=r.SlotId AND b.StockState<>''QUARANTINE''),0) AS Diff
        FROM r
    ), e AS
    (   /* khong tru qua so phien nay da xuat khoi Slot; C# da pick truoc thi Diff<=0 */
        SELECT SlotLotId,Qty,Cum,CASE WHEN Diff<Issued THEN Diff ELSE Issued END AS Excess FROM s
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM e WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N''QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.'',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;
END;';
EXEC(N'ALTER PROCEDURE dbo.usp_FVN_SlotLot_TrimAfterDelivery @DeliverySessionId uniqueidentifier
AS
BEGIN
    SET NOCOUNT ON;
    IF @@TRANCOUNT=0 THROW 68302,N''Must run inside the confirm transaction.'',1;
    DECLARE @K TABLE(SiteCode nvarchar(30) NOT NULL,PartNo nvarchar(100) NOT NULL,MaterialLotId bigint NOT NULL,SlotId int NOT NULL,
                     Allocated decimal(19,6) NOT NULL,Issued decimal(19,6) NOT NULL,
                     PRIMARY KEY(SiteCode,PartNo,MaterialLotId,SlotId));
    DECLARE @T TABLE(SlotLotId int PRIMARY KEY,Qty decimal(19,6),Cum decimal(19,6),Excess decimal(19,6));

    INSERT @K(SiteCode,PartNo,MaterialLotId,SlotId,Allocated,Issued)
    SELECT SiteCode,PartNo,MaterialLotId,SlotId,SUM(A),SUM(I)
    FROM
    (
        SELECT SiteCode,PartNo,MaterialLotId,SlotId,CONVERT(decimal(19,6),AllocatedQty) AS A,CONVERT(decimal(19,6),0) AS I
        FROM MES.FVN_DeliveryAllocation
        WHERE DeliverySessionId=@DeliverySessionId AND AllocationStatus=''POSTED'' AND SlotId>0
        UNION ALL
        SELECT SiteCode,PartNo,MaterialLotId,FromSlotId,0,CONVERT(decimal(19,6),Quantity)
        FROM MES.FVN_InventoryTransaction
        WHERE ReferenceType=''DELIVERY'' AND ReferenceNo=CONVERT(nvarchar(36),@DeliverySessionId)
          AND MovementType=''ISSUE'' AND FromSlotId>0
    ) x
    GROUP BY SiteCode,PartNo,MaterialLotId,SlotId;

    /* H-02.1: sổ cái phải khớp allocation theo Slot */
    IF EXISTS(SELECT 1 FROM @K WHERE Allocated<>Issued)
        THROW 68450,N''TRIM: ISSUE trên sổ cái không khớp allocation theo Slot.'',1;

    /* H-02.2: allocation không có Slot nhưng Slot của Location đó đang chiếu LOT này mà không có balance theo Slot */
    IF EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
              JOIN dbo.FVN_SlotMesLocation m ON m.SiteCode=a.SiteCode AND m.LocationNo=a.LocationNo AND m.IsPrimary=1 AND m.IsActive=1
              JOIN dbo.FVN_SlotLot sl ON sl.SiteCode=m.SiteCode AND sl.SlotId=m.SlotId AND sl.ItemCode=a.PartNo AND sl.MaterialLotId=a.MaterialLotId
              WHERE a.DeliverySessionId=@DeliverySessionId AND a.AllocationStatus=''POSTED'' AND ISNULL(a.SlotId,0)=0
                AND ISNULL(sl.PhieuStatus,0)=0 AND sl.Quantity>0
                AND NOT EXISTS(SELECT 1 FROM MES.FVN_InventoryBalance b WHERE b.SiteCode=sl.SiteCode AND b.PartNo=sl.ItemCode
                               AND b.MaterialLotId=sl.MaterialLotId AND b.SlotId=sl.SlotId))
        THROW 68451,N''TRIM: allocation không gắn Slot trong khi SlotLot còn hàng của LOT này.'',1;

    /* H-02.3: dòng SlotLot thiếu MaterialLotId sẽ bị bỏ sót */
    IF EXISTS(SELECT 1 FROM @K k
              JOIN MES.FVN_MaterialLot ml ON ml.SiteCode=k.SiteCode AND ml.PartNo=k.PartNo AND ml.MaterialLotId=k.MaterialLotId
              JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId AND sl.ItemCode=k.PartNo AND sl.LotNo=ml.LotNo
              WHERE sl.MaterialLotId IS NULL AND sl.Quantity>0 AND ISNULL(sl.PhieuStatus,0)=0)
        THROW 68452,N''TRIM: SlotLot thiếu MaterialLotId.'',1;

    /* H-02.4: chỉ hiểu 0 (khả dụng) và 3 (cách ly). Giá trị khác: không đoán. */
    IF EXISTS(SELECT 1 FROM @K k
              JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId
                   AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
              WHERE sl.Quantity>0 AND ISNULL(sl.PhieuStatus,0) NOT IN(0,3))
        THROW 68453,N''TRIM: SlotLot của LOT đang giao có PhieuStatus ngoài 0/3.'',1;

    ;WITH r AS
    (
        SELECT sl.SlotLotId,sl.SiteCode,sl.SlotId,sl.ItemCode,sl.MaterialLotId,sl.ImportDate,
               CONVERT(decimal(19,6),sl.Quantity) AS Qty,k.Issued,
               CASE WHEN EXISTS(SELECT 1 FROM MES.FVN_DeliveryAllocation a
                                JOIN MES.FVN_DeliveryScan c ON c.DeliveryScanId=a.DeliveryScanId
                                WHERE a.DeliverySessionId=@DeliverySessionId AND a.MaterialLotId=sl.MaterialLotId
                                  AND c.QrPayload=sl.QrData) THEN 0 ELSE 1 END AS ScanRank
        FROM @K k
        JOIN dbo.FVN_SlotLot sl WITH(UPDLOCK,HOLDLOCK) ON sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId
             AND sl.ItemCode=k.PartNo AND sl.MaterialLotId=k.MaterialLotId
        WHERE ISNULL(sl.PhieuStatus,0)=0 AND sl.Quantity>0
    ), s AS
    (
        SELECT r.SlotLotId,r.Qty,r.Issued,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId
                   ORDER BY r.ScanRank,r.ImportDate,r.SlotLotId ROWS UNBOUNDED PRECEDING) AS Cum,
               SUM(r.Qty) OVER(PARTITION BY r.SiteCode,r.SlotId,r.ItemCode,r.MaterialLotId)
               -ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b
                        WHERE b.SiteCode=r.SiteCode AND b.PartNo=r.ItemCode AND b.MaterialLotId=r.MaterialLotId
                          AND b.SlotId=r.SlotId AND b.StockState<>''QUARANTINE''),0) AS Diff
        FROM r
    ), e AS
    (   /* không trừ quá số phiên này đã xuất; C# đã pick trước thì Diff<=0 */
        SELECT SlotLotId,Qty,Cum,CASE WHEN Diff<Issued THEN Diff ELSE Issued END AS Excess FROM s
    )
    INSERT @T SELECT SlotLotId,Qty,Cum,Excess FROM e WHERE Excess>0 AND Cum-Qty<Excess;

    IF EXISTS(SELECT 1 FROM @T WHERE Excess<>FLOOR(Excess))
        THROW 68303,N''QTY_MISMATCH: fractional quantity cannot be projected to FVN_SlotLot.'',1;

    DELETE sl FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId WHERE t.Cum<=t.Excess;
    UPDATE sl SET Quantity=t.Cum-t.Excess FROM dbo.FVN_SlotLot sl JOIN @T t ON t.SlotLotId=sl.SlotLotId
    WHERE t.Cum>t.Excess;

    /* H-02.5: hậu kiểm - SlotLot khả dụng không được lớn hơn tồn MES */
    IF EXISTS(SELECT 1 FROM @K k
              WHERE ISNULL((SELECT SUM(CONVERT(decimal(19,6),sl.Quantity)) FROM dbo.FVN_SlotLot sl
                            WHERE sl.SiteCode=k.SiteCode AND sl.SlotId=k.SlotId AND sl.ItemCode=k.PartNo
                              AND sl.MaterialLotId=k.MaterialLotId AND ISNULL(sl.PhieuStatus,0)=0),0)
                  > ISNULL((SELECT SUM(b.OnHandQty) FROM MES.FVN_InventoryBalance b
                            WHERE b.SiteCode=k.SiteCode AND b.SlotId=k.SlotId AND b.PartNo=k.PartNo
                              AND b.MaterialLotId=k.MaterialLotId AND b.StockState<>''QUARANTINE''),0))
        THROW 68454,N''TRIM: sau khi trừ, SlotLot vẫn lớn hơn tồn MES (lệch có sẵn). Đối soát rồi xác nhận lại.'',1;
END;');
EXEC #FvnSeal '430';
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('430',N'H-02 SlotLot trim fail-closed');
COMMIT TRANSACTION;
PRINT N'430 OK';
GO
