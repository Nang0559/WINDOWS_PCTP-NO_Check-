/* 431 - N-01 N-02 SlotLot keeps PhieuStatus, per-slot reconcile. CHƯA CHẠY trên SQL Server: chạy trên bản sao trước. Chạy khi đã DỪNG quét/xác nhận giao hàng.
   SSMS (F5) hoặc: sqlcmd -b -I -f 65001. Rollback: Rollback/431_ROLLBACK.sql */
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
IF NOT EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='430') THROW 68910,N'Cần migration 430.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='431' AND MigrationName<>N'N-01 N-02 SlotLot keeps PhieuStatus, per-slot reconcile') THROW 68912,N'Số 431 đã dùng cho việc khác.',1;
IF EXISTS(SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion='431') THROW 68911,N'431 đã có trong ledger, không chạy lại.',1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.FVN_FixLo3Backup',N'U') IS NULL
    CREATE TABLE MES.FVN_FixLo3Backup(MigrationVersion varchar(10) NOT NULL,ObjectName nvarchar(400) NOT NULL,
        DefinitionBefore nvarchar(max) NOT NULL,DefinitionAfter nvarchar(max) NULL);
EXEC #FvnBackup '431',N'dbo.usp_FVN_Slot_SaveLots';
EXEC #FvnBackup '431',N'dbo.usp_FVN_Delivery_ConfirmStock';
EXEC #FvnBackup '431',N'dbo.usp_FVN_Delivery_ConfirmStockPlan';
EXEC #FvnBackup '431',N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection';
EXEC #FvnExpect N'dbo.usp_FVN_Slot_SaveLots',N'/* ------------------------------------------------------------------ 8. consumers that multiplied stock */
/* 8a. 019 slot save: compare against the whole Location (all Slots that share it) */
CREATE PROCEDURE dbo.usp_FVN_Slot_SaveLots
        @SiteCode nvarchar(30),
        @SlotId int,
        @Lots dbo.FVN_SlotLotTableType READONLY
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        DECLARE @LocationNo nvarchar(100), @LockResult int;
        DECLARE @LockResource nvarchar(255);

        IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'''') IS NULL
            THROW 51910, ''SiteCode is required.'', 1;

        IF NOT EXISTS
        (
            SELECT 1 FROM dbo.FVN_Slot
            WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND IsActive=1
        )
            THROW 51911, ''Slot does not exist or is inactive for this SiteCode.'', 1;

        SELECT @LocationNo=LocationNo
        FROM dbo.FVN_SlotMesLocation
        WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND IsPrimary=1 AND IsActive=1;

        IF @LocationNo IS NULL
            THROW 51912, ''Slot has no active primary MES location mapping.'', 1;

        IF EXISTS (SELECT 1 FROM @Lots WHERE Quantity < 0)
            THROW 51913, ''SlotLot quantity cannot be negative.'', 1;

        IF EXISTS
        (
            SELECT 1 FROM @Lots l
            WHERE NOT EXISTS
            (
                SELECT 1 FROM IFS.FVN_InventoryPart p
                WHERE p.SiteCode=@SiteCode AND p.PartNo=l.ItemCode
            )
        )
            THROW 51914, ''A SlotLot item does not exist in IFS for the supplied SiteCode.'', 1;

        IF EXISTS
        (
            SELECT 1 FROM @Lots l
            WHERE NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_MaterialLot ml
                WHERE ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo
            )
        )
            THROW 51915, ''A SlotLot LOT has no canonical MES.FVN_MaterialLot identity.'', 1;

        /* 096: slots of one Kho share one Location, so saves are serialized per Location, not per Slot. */
        SET @LockResource = N''PCTP_SLOT_SAVE:'' + @SiteCode + N'':'' + @LocationNo;

        BEGIN TRY
            BEGIN TRANSACTION;

            EXEC @LockResult=sys.sp_getapplock
                @Resource=@LockResource,
                @LockMode=''Exclusive'',
                @LockOwner=''Transaction'',
                @LockTimeout=10000;

            IF @LockResult < 0
                THROW 51916, ''Could not acquire the slot save lock.'', 1;

            /* Compare the entire new slot projection with canonical MES on-hand.
               Compare aggregate by (SiteCode, PartNo, MaterialLotId), not QR rows. */
            DECLARE @NewProjection TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );
            DECLARE @MesProjection TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );

            INSERT INTO @NewProjection (PartNo, MaterialLotId, Qty)
            SELECT l.ItemCode, ml.MaterialLotId, SUM(CONVERT(decimal(19,6),l.Quantity))
            FROM @Lots l
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo
            GROUP BY l.ItemCode, ml.MaterialLotId;

            /* 096: the MES balance is per Location; when several Slots share it, the saved Slot must be compared together
               with the LOT rows that the OTHER Slots of the same Location already hold. One Slot per Location: nothing is added. */
            DECLARE @OtherSlots TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );
            INSERT INTO @OtherSlots (PartNo, MaterialLotId, Qty)
            SELECT ml.PartNo, ml.MaterialLotId, SUM(CONVERT(decimal(19,6),sl.Quantity))
            FROM dbo.FVN_SlotLot sl
            INNER JOIN dbo.FVN_SlotMesLocation om
                ON om.SiteCode=sl.SiteCode AND om.SlotId=sl.SlotId AND om.LocationNo=@LocationNo
               AND om.IsPrimary=1 AND om.IsActive=1
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=sl.SiteCode AND ml.PartNo=sl.ItemCode AND ml.LotNo=sl.LotNo
            WHERE sl.SiteCode=@SiteCode AND sl.SlotId<>@SlotId
            GROUP BY ml.PartNo, ml.MaterialLotId;

            UPDATE n SET n.Qty = n.Qty + o.Qty
            FROM @NewProjection n
            INNER JOIN @OtherSlots o ON o.PartNo=n.PartNo AND o.MaterialLotId=n.MaterialLotId;

            INSERT INTO @NewProjection (PartNo, MaterialLotId, Qty)
            SELECT o.PartNo, o.MaterialLotId, o.Qty
            FROM @OtherSlots o
            WHERE NOT EXISTS (SELECT 1 FROM @NewProjection n WHERE n.PartNo=o.PartNo AND n.MaterialLotId=o.MaterialLotId);

            INSERT INTO @MesProjection (PartNo, MaterialLotId, Qty)
            SELECT b.PartNo, b.MaterialLotId, SUM(b.OnHandQty)
            FROM MES.FVN_InventoryBalance b WITH (UPDLOCK,HOLDLOCK)
            WHERE b.SiteCode=@SiteCode AND b.LocationNo=@LocationNo AND b.SlotId=@SlotId
            GROUP BY b.PartNo, b.MaterialLotId;

            IF EXISTS
            (
                SELECT 1
                FROM @NewProjection n
                FULL OUTER JOIN @MesProjection m
                    ON m.PartNo=n.PartNo AND m.MaterialLotId=n.MaterialLotId
                WHERE ISNULL(n.Qty,0) <> ISNULL(m.Qty,0)
            )
                THROW 51917, ''SlotLot projection does not match MES.FVN_InventoryBalance. Post stock movement first.'', 1;

            DELETE FROM dbo.FVN_SlotLot
            WHERE SiteCode=@SiteCode AND SlotId=@SlotId;

            INSERT INTO dbo.FVN_SlotLot
            (
                SiteCode, SlotId, ItemCode, LotNo, Quantity, TemCode, QrData,
                ImportDate, CreatedDate, NgaySX, SoPhieuTong, MaPhieu, MaterialLotId
            )
            SELECT
                @SiteCode, @SlotId, l.ItemCode, l.LotNo, l.Quantity, l.TemCode, l.QrData,
                l.ImportDate, GETDATE(), l.NgaySX, l.SoPhieuTong, l.MaPhieu, ml.MaterialLotId
            FROM @Lots l
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;';
EXEC(N'/* ------------------------------------------------------------------ 8. consumers that multiplied stock */
/* 8a. 019 slot save: compare against the whole Location (all Slots that share it) */
ALTER PROCEDURE dbo.usp_FVN_Slot_SaveLots
        @SiteCode nvarchar(30),
        @SlotId int,
        @Lots dbo.FVN_SlotLotTableType READONLY
    AS
    BEGIN
        SET NOCOUNT ON;
        SET XACT_ABORT ON;

        DECLARE @LocationNo nvarchar(100), @LockResult int;
        DECLARE @LockResource nvarchar(255);

        IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'''') IS NULL
            THROW 51910, ''SiteCode is required.'', 1;

        IF NOT EXISTS
        (
            SELECT 1 FROM dbo.FVN_Slot
            WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND IsActive=1
        )
            THROW 51911, ''Slot does not exist or is inactive for this SiteCode.'', 1;

        SELECT @LocationNo=LocationNo
        FROM dbo.FVN_SlotMesLocation
        WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND IsPrimary=1 AND IsActive=1;

        IF @LocationNo IS NULL
            THROW 51912, ''Slot has no active primary MES location mapping.'', 1;

        IF EXISTS (SELECT 1 FROM @Lots WHERE Quantity < 0)
            THROW 51913, ''SlotLot quantity cannot be negative.'', 1;

        IF EXISTS
        (
            SELECT 1 FROM @Lots l
            WHERE NOT EXISTS
            (
                SELECT 1 FROM IFS.FVN_InventoryPart p
                WHERE p.SiteCode=@SiteCode AND p.PartNo=l.ItemCode
            )
        )
            THROW 51914, ''A SlotLot item does not exist in IFS for the supplied SiteCode.'', 1;

        IF EXISTS
        (
            SELECT 1 FROM @Lots l
            WHERE NOT EXISTS
            (
                SELECT 1 FROM MES.FVN_MaterialLot ml
                WHERE ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo
            )
        )
            THROW 51915, ''A SlotLot LOT has no canonical MES.FVN_MaterialLot identity.'', 1;

        /* 096: slots of one Kho share one Location, so saves are serialized per Location, not per Slot. */
        SET @LockResource = N''PCTP_SLOT_SAVE:'' + @SiteCode + N'':'' + @LocationNo;

        BEGIN TRY
            BEGIN TRANSACTION;

            EXEC @LockResult=sys.sp_getapplock
                @Resource=@LockResource,
                @LockMode=''Exclusive'',
                @LockOwner=''Transaction'',
                @LockTimeout=10000;

            IF @LockResult < 0
                THROW 51916, ''Could not acquire the slot save lock.'', 1;

            /* Compare the entire new slot projection with canonical MES on-hand.
               Compare aggregate by (SiteCode, PartNo, MaterialLotId), not QR rows. */
            DECLARE @NewProjection TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );
            DECLARE @MesProjection TABLE
            (
                PartNo nvarchar(100) NOT NULL,
                MaterialLotId bigint NOT NULL,
                Qty decimal(19,6) NOT NULL,
                PRIMARY KEY (PartNo, MaterialLotId)
            );

            INSERT INTO @NewProjection (PartNo, MaterialLotId, Qty)
            SELECT l.ItemCode, ml.MaterialLotId, SUM(CONVERT(decimal(19,6),l.Quantity))
            FROM @Lots l
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo
            GROUP BY l.ItemCode, ml.MaterialLotId;

            /* 431: khóa dòng của Slot; dòng PhieuStatus<>0 được GIỮ NGUYÊN, không xóa/không ghi lại. */
            DECLARE @Kept TABLE(PartNo nvarchar(100) NOT NULL, MaterialLotId bigint NULL, Qty decimal(19,6) NOT NULL);
            INSERT INTO @Kept (PartNo, MaterialLotId, Qty)
            SELECT sl.ItemCode, ml.MaterialLotId, CONVERT(decimal(19,6),sl.Quantity)
            FROM dbo.FVN_SlotLot sl WITH (UPDLOCK,HOLDLOCK)
            LEFT JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=sl.SiteCode AND ml.PartNo=sl.ItemCode AND ml.LotNo=sl.LotNo
            WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@SlotId
              AND ISNULL(sl.PhieuStatus,0) NOT IN (0,3) AND sl.Quantity>0;

            IF EXISTS (SELECT 1 FROM @Kept WHERE MaterialLotId IS NULL)
                THROW 51919, ''A retained SlotLot row has no MES.FVN_MaterialLot identity.'', 1;

            UPDATE n SET n.Qty = n.Qty + k.Qty
            FROM @NewProjection n
            INNER JOIN (SELECT PartNo, MaterialLotId, SUM(Qty) AS Qty FROM @Kept GROUP BY PartNo, MaterialLotId) k
                ON k.PartNo=n.PartNo AND k.MaterialLotId=n.MaterialLotId;

            INSERT INTO @NewProjection (PartNo, MaterialLotId, Qty)
            SELECT k.PartNo, k.MaterialLotId, SUM(k.Qty)
            FROM @Kept k
            WHERE NOT EXISTS (SELECT 1 FROM @NewProjection n WHERE n.PartNo=k.PartNo AND n.MaterialLotId=k.MaterialLotId)
            GROUP BY k.PartNo, k.MaterialLotId;

            INSERT INTO @MesProjection (PartNo, MaterialLotId, Qty)
            SELECT b.PartNo, b.MaterialLotId, SUM(b.OnHandQty)
            FROM MES.FVN_InventoryBalance b WITH (UPDLOCK,HOLDLOCK)
            WHERE b.SiteCode=@SiteCode AND b.LocationNo=@LocationNo AND b.SlotId=@SlotId AND b.StockState<>''QUARANTINE''
            GROUP BY b.PartNo, b.MaterialLotId;

            IF EXISTS
            (
                SELECT 1
                FROM @NewProjection n
                FULL OUTER JOIN @MesProjection m
                    ON m.PartNo=n.PartNo AND m.MaterialLotId=n.MaterialLotId
                WHERE ISNULL(n.Qty,0) <> ISNULL(m.Qty,0)
            )
                THROW 51917, ''SlotLot projection does not match MES.FVN_InventoryBalance. Post stock movement first.'', 1;

            DELETE FROM dbo.FVN_SlotLot
            WHERE SiteCode=@SiteCode AND SlotId=@SlotId AND ISNULL(PhieuStatus,0)=0;

            INSERT INTO dbo.FVN_SlotLot
            (
                SiteCode, SlotId, ItemCode, LotNo, Quantity, TemCode, QrData,
                ImportDate, CreatedDate, NgaySX, SoPhieuTong, MaPhieu, MaterialLotId, PhieuStatus
            )
            SELECT
                @SiteCode, @SlotId, l.ItemCode, l.LotNo, l.Quantity, l.TemCode, l.QrData,
                l.ImportDate, GETDATE(), l.NgaySX, l.SoPhieuTong, l.MaPhieu, ml.MaterialLotId, 0
            FROM @Lots l
            INNER JOIN MES.FVN_MaterialLot ml
                ON ml.SiteCode=@SiteCode AND ml.PartNo=l.ItemCode AND ml.LotNo=l.LotNo;

            COMMIT TRANSACTION;
        END TRY
        BEGIN CATCH
            IF XACT_STATE()<>0 ROLLBACK TRANSACTION;
            THROW;
        END CATCH
    END;');
EXEC #FvnReplace N'dbo.usp_FVN_Delivery_ConfirmStock',N'AND sl.Quantity-ISNULL(t.Taken,0)>0;',N'AND ISNULL(sl.PhieuStatus,0)=0 AND sl.Quantity-ISNULL(t.Taken,0)>0;',1;
EXEC #FvnReplace N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'AND sl.LotNo=n.LotNo AND sl.Quantity>0 JOIN',N'AND sl.LotNo=n.LotNo AND sl.Quantity>0 AND ISNULL(sl.PhieuStatus,0)=0 JOIN',1;
EXEC #FvnReplace N'dbo.usp_FVN_Delivery_ConfirmStockPlan',N'AND sl.ItemCode=p.PartNo AND sl.Quantity>0 JOIN',N'AND sl.ItemCode=p.PartNo AND sl.Quantity>0 AND ISNULL(sl.PhieuStatus,0)=0 JOIN',1;
EXEC #FvnReplace N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection',N'AND ItemCode=@PartNo AND LotNo=@LotNo AND Quantity>0',N'AND ItemCode=@PartNo AND LotNo=@LotNo AND Quantity>0 AND ISNULL(PhieuStatus,0)=0',1;
EXEC #FvnReplace N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection',N'WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@FromSlotId AND sl.Quantity-ISNULL(s.Take,0)>0;',N'WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@FromSlotId AND ISNULL(sl.PhieuStatus,0)=0 AND sl.Quantity-ISNULL(s.Take,0)>0;',1;
EXEC #FvnReplace N'MES.usp_FVN_CustomerOrderPart_MoveSlotProjection',N'WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@ToSlotId AND sl.Quantity>0;',N'WHERE sl.SiteCode=@SiteCode AND sl.SlotId=@ToSlotId AND ISNULL(sl.PhieuStatus,0)=0 AND sl.Quantity>0;',1;
EXEC #FvnSeal '431';
INSERT MES.FVN_SchemaMigration(MigrationVersion,MigrationName) VALUES('431',N'N-01 N-02 SlotLot keeps PhieuStatus, per-slot reconcile');
COMMIT TRANSACTION;
PRINT N'431 OK';
GO
