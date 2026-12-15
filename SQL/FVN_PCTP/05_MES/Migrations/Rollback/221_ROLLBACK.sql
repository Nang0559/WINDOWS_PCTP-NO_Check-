/* Rollback 221: restore the 061 Release and 220 Re-issue bodies, the old unique keys, and drop TemNo + the helper procedure.
   Refuses to run while any LOT already groups more than one tem (the old schema requires one MaterialLot per tem). */
SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 59844, 'Rollback 221 may run only in FVN_PCTP.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE MaterialLotId IS NOT NULL GROUP BY MaterialLotId HAVING COUNT(*) > 1)
    THROW 59845, 'Rollback 221 refused: a MaterialLot is shared by several tems.', 1;
IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot GROUP BY LotNo HAVING COUNT(*) > 1)
    THROW 59846, 'Rollback 221 refused: a LotNo is shared by several tems.', 1;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPO_Release
    @PurchaseOrderId bigint, @ReleasedBy nvarchar(100), @LotIssueDate date = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderId IS NULL OR @PurchaseOrderId <= 0 THROW 53210, 'PurchaseOrderId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ReleasedBy)), N'') IS NULL THROW 53211, 'ReleasedBy is required.', 1;
    SET @LotIssueDate = ISNULL(@LotIssueDate, CONVERT(date, GETDATE()));
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @Status varchar(20), @SupplierCode nvarchar(60), @SiteCode nvarchar(30);
        SELECT @Status = Status, @SupplierCode = SupplierCode, @SiteCode = SiteCode
          FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK)
         WHERE PurchaseOrderId = @PurchaseOrderId;
        IF @Status IS NULL THROW 53212, 'Component purchase order was not found.', 1;
        IF @Status IN ('CANCELLED', 'CLOSED') THROW 53213, 'Closed/cancelled order cannot be released.', 1;
        IF @Status IN ('RELEASED', 'PARTIALLY_RECEIVED', 'RECEIVED')
        BEGIN
            COMMIT TRANSACTION;
            SELECT l.ComponentLotId, l.MaterialLotId, l.LotNo, l.QrPayload, l.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription
              FROM MES.FVN_ComponentLot l JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = l.PurchaseOrderLineId
             WHERE p.PurchaseOrderId = @PurchaseOrderId ORDER BY p.[LineNo], l.ComponentLotId;
            RETURN;
        END;
        IF @Status <> 'VALIDATED' THROW 53214, 'Only a VALIDATED MES order can be released.', 1;
        IF EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId AND (SiteCode <> @SiteCode OR OrderQty <= 0))
            THROW 53215, 'Order line SiteCode or quantity is invalid.', 1;
        IF NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderId = @PurchaseOrderId)
            THROW 53216, 'Order has no lines.', 1;

        /* Every part that still needs LOT must have an active packing spec (supplier-specific or generic). */
        DECLARE @Missing nvarchar(2000), @MissingMsg nvarchar(2047);
        SET @Missing = (SELECT N', ' + x.PartNo
                          FROM (SELECT DISTINCT l.PartNo
                                  FROM MES.FVN_ComponentPurchaseOrderLine l
                                 WHERE l.PurchaseOrderId = @PurchaseOrderId
                                   AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.PurchaseOrderLineId = l.PurchaseOrderLineId)
                                   AND NOT EXISTS (SELECT 1 FROM MES.FVN_ComponentPackSpec s
                                                    WHERE s.SiteCode = l.SiteCode AND s.PartNo = l.PartNo AND s.IsActive = 1
                                                      AND s.SupplierCode IN (@SupplierCode, N''))) x
                         ORDER BY x.PartNo
                           FOR XML PATH(N''), TYPE).value(N'.', N'nvarchar(2000)');
        IF @Missing IS NOT NULL
        BEGIN
            SET @MissingMsg = N'Chưa có quy cách đóng gói cho mã: ' + STUFF(@Missing, 1, 2, N'') + N'. Khai báo quy cách rồi phát hành lại.';
            THROW 54360, @MissingMsg, 1;
        END;

        DECLARE @LineId bigint, @PartNo nvarchar(100), @Qty decimal(18,3), @ItemId5 char(5), @SupplierId5 char(5), @DocNo nvarchar(40),
                @BaseLot nvarchar(120), @LotNo nvarchar(120), @Qr nvarchar(500), @MaterialLotId bigint, @ComponentLotId bigint,
                @Pack decimal(18,3), @Count int, @K int, @LotQty decimal(18,3);
        EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode = @SupplierCode, @SupplierId5 = @SupplierId5 OUTPUT;
        DECLARE c CURSOR LOCAL FAST_FORWARD FOR
            SELECT PurchaseOrderLineId, PartNo, OrderQty FROM MES.FVN_ComponentPurchaseOrderLine WITH (UPDLOCK, HOLDLOCK)
             WHERE PurchaseOrderId = @PurchaseOrderId ORDER BY [LineNo];
        OPEN c; FETCH NEXT FROM c INTO @LineId, @PartNo, @Qty;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @LineId)
            BEGIN
                IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @LineId AND MaterialLotId IS NULL)
                    THROW 53218, 'Component LOT exists but canonical MaterialLot link is missing; reconcile before release.', 1;
            END
            ELSE
            BEGIN
                SELECT TOP (1) @Pack = s.PackQty
                  FROM MES.FVN_ComponentPackSpec s
                 WHERE s.SiteCode = @SiteCode AND s.PartNo = @PartNo AND s.IsActive = 1 AND s.SupplierCode IN (@SupplierCode, N'')
                 ORDER BY CASE WHEN s.SupplierCode = N'' THEN 1 ELSE 0 END;
                SET @Count = CONVERT(int, CEILING(@Qty / @Pack));
                IF @Count > 5000 THROW 54361, N'Quy cách đóng gói quá nhỏ so với số lượng đặt: vượt 5000 tem cho một dòng.', 1;

                EXEC MES.usp_FVN_AllocateItemId5 @SiteCode = @SiteCode, @PartNo = @PartNo, @ItemId5 = @ItemId5 OUTPUT;
                SET @DocNo = CONVERT(varchar(20), @PurchaseOrderId) + N'-' + CONVERT(varchar(20), @LineId);
                SET @BaseLot = CONVERT(char(6), @LotIssueDate, 12) + @SupplierId5 + @ItemId5 + @DocNo;
                SET @K = 1;
                WHILE @K <= @Count
                BEGIN
                    SET @LotQty = CASE WHEN @K < @Count THEN @Pack ELSE @Qty - @Pack * (@Count - 1) END;
                    SET @LotNo = @BaseLot + N'-' + CONVERT(nvarchar(10), @K);
                    IF LEN(@LotNo) > 120 THROW 53217, 'Generated component LOT exceeds 120 characters.', 1;
                    SET @Qr = N'FVN1|' + @LotNo;
                    INSERT MES.FVN_ComponentLot (PurchaseOrderLineId, SiteCode, PartNo, SupplierCode, LotNo, LotIssueDate, IssuedQty, QrPayload)
                    VALUES (@LineId, @SiteCode, @PartNo, @SupplierCode, @LotNo, @LotIssueDate, @LotQty, @Qr);
                    SET @ComponentLotId = SCOPE_IDENTITY();
                    INSERT MES.FVN_MaterialLot (SiteCode, PartNo, LotNo, LotType, SupplierLotNo, SupplierCode, LotStatus, SourceSystem, SourceReference)
                    VALUES (@SiteCode, @PartNo, @LotNo, 'RAW', @LotNo, @SupplierCode, 'BLOCKED', 'MES', N'COMPONENT_PO:' + CONVERT(nvarchar(30), @ComponentLotId));
                    SET @MaterialLotId = SCOPE_IDENTITY();
                    UPDATE MES.FVN_ComponentLot SET MaterialLotId = @MaterialLotId WHERE ComponentLotId = @ComponentLotId;
                    SET @K += 1;
                END;
            END;
            FETCH NEXT FROM c INTO @LineId, @PartNo, @Qty;
        END;
        CLOSE c; DEALLOCATE c;
        UPDATE MES.FVN_ComponentPurchaseOrder
           SET Status = 'RELEASED', ReleasedAtUtc = SYSUTCDATETIME(), ReleasedBy = @ReleasedBy,
               UpdatedAtUtc = SYSUTCDATETIME(), UpdatedBy = @ReleasedBy
         WHERE PurchaseOrderId = @PurchaseOrderId;
        COMMIT TRANSACTION;
        SELECT l.ComponentLotId, l.MaterialLotId, l.LotNo, l.QrPayload, l.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription
          FROM MES.FVN_ComponentLot l JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = l.PurchaseOrderLineId
         WHERE p.PurchaseOrderId = @PurchaseOrderId ORDER BY p.[LineNo], l.ComponentLotId;
    END TRY
    BEGIN CATCH
        IF CURSOR_STATUS('local', 'c') >= 0 CLOSE c;
        IF CURSOR_STATUS('local', 'c') > -3 DEALLOCATE c;
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH
END;
GO
ALTER PROCEDURE MES.usp_FVN_ComponentPoLine_ReissueRemaining
    @PurchaseOrderLineId bigint,
    @ActorCode           nvarchar(100),
    @Reason              nvarchar(500),
    @PackQty             decimal(18,3) = NULL,   /* NULL = packing spec of the line */
    @ReplaceUnreceived   bit           = 0,      /* 1 = recall LOTs with nothing received first, then re-issue their quantity too */
    @ReopenShortClosed   bit           = 0,      /* 1 = make the short-closed quantity expected again */
    @ExtraQty            decimal(18,3) = 0,      /* over-delivery accepted: raises OrderQty of the line */
    @CorrelationId       uniqueidentifier = NULL
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF @PurchaseOrderLineId IS NULL OR @PurchaseOrderLineId <= 0 THROW 54390, 'PurchaseOrderLineId is required.', 1;
    IF NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL THROW 54391, 'ActorCode is required.', 1;
    SET @Reason = NULLIF(LTRIM(RTRIM(@Reason)), N'');
    IF @Reason IS NULL THROW 54392, 'Re-issue reason is required.', 1;
    IF @PackQty IS NOT NULL AND @PackQty <= 0 THROW 54393, 'PackQty must be positive.', 1;
    SET @ExtraQty = ISNULL(@ExtraQty, 0);
    IF @ExtraQty < 0 THROW 54394, 'ExtraQty cannot be negative.', 1;
    BEGIN TRY
        BEGIN TRANSACTION;
        DECLARE @POId bigint, @Status varchar(20), @StatusCode int, @SiteCode nvarchar(30), @SupplierCode nvarchar(60),
                @PartNo nvarchar(100), @LineNo int, @OrderQty decimal(18,3), @Short decimal(18,3), @Covered decimal(18,3),
                @Uncovered decimal(18,3), @Count int, @K int, @LotQty decimal(18,3), @Pack decimal(18,3),
                @ItemId5 char(5), @SupplierId5 char(5), @BaseLot nvarchar(120), @LotNo nvarchar(120), @Qr nvarchar(500),
                @ComponentLotId bigint, @MaterialLotId bigint, @IssueDate date = CONVERT(date, GETDATE()), @Ev nvarchar(500),
                @NewFirstLotId bigint, @Replaced int = 0;
        SELECT @POId = PurchaseOrderId, @SiteCode = SiteCode, @PartNo = PartNo, @LineNo = [LineNo]
          FROM MES.FVN_ComponentPurchaseOrderLine WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        IF @POId IS NULL THROW 54395, 'Component PO line was not found.', 1;
        SELECT @Status = Status, @SupplierCode = SupplierCode FROM MES.FVN_ComponentPurchaseOrder WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderId = @POId;
        IF @Status NOT IN ('RELEASED', 'PARTIALLY_RECEIVED', 'RECEIVED')
            THROW 54396, 'Labels can be re-issued only for a RELEASED, PARTIALLY_RECEIVED or RECEIVED order.', 1;
        SET @StatusCode = MES.fn_FVN_ComponentPoStatusCode(@Status);
        SELECT @OrderQty = OrderQty, @Short = ShortClosedQty
          FROM MES.FVN_ComponentPurchaseOrderLine WITH (UPDLOCK, HOLDLOCK) WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        IF @ReplaceUnreceived = 1
        BEGIN
            INSERT MES.FVN_ComponentLotLabelHistory (ComponentLotId, ActionCode, CopyCount, Reason, RequestedBy)
            SELECT ComponentLotId, 'VOID', 1, LEFT(N'Re-issue: ' + @Reason, 300), @ActorCode
              FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'ISSUED' AND ReceivedQty = 0;
            SET @Replaced = @@ROWCOUNT;
            UPDATE MES.FVN_ComponentLot SET Status = 'CANCELLED'
             WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status = 'ISSUED' AND ReceivedQty = 0;
            DELETE k FROM MES.FVN_ComponentLabelClaim k
             WHERE k.TargetKind = 'LOT' AND k.PurchaseOrderId = @POId
               AND EXISTS (SELECT 1 FROM MES.FVN_ComponentLot c WHERE c.ComponentLotId = k.TargetId AND c.Status = 'CANCELLED');
        END;
        IF @ReopenShortClosed = 1 SET @Short = 0;
        IF @ExtraQty > 0 SET @OrderQty = @OrderQty + @ExtraQty;
        UPDATE MES.FVN_ComponentPurchaseOrderLine
           SET OrderQty = @OrderQty, ShortClosedQty = @Short,
               ShortCloseReason = CASE WHEN @Short = 0 THEN NULL ELSE ShortCloseReason END,
               ShortClosedBy    = CASE WHEN @Short = 0 THEN NULL ELSE ShortClosedBy END,
               ShortClosedAtUtc = CASE WHEN @Short = 0 THEN NULL ELSE ShortClosedAtUtc END
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId;

        SELECT @Covered = ISNULL(SUM(IssuedQty), 0) FROM MES.FVN_ComponentLot
         WHERE PurchaseOrderLineId = @PurchaseOrderLineId AND Status <> 'CANCELLED';
        SET @Uncovered = @OrderQty - @Short - @Covered;
        IF @Uncovered <= 0 THROW 54397, 'Every remaining quantity of this line is already covered by active LOT labels.', 1;

        SET @Pack = @PackQty;
        IF @Pack IS NULL
            SELECT TOP (1) @Pack = s.PackQty FROM MES.FVN_ComponentPackSpec s
             WHERE s.SiteCode = @SiteCode AND s.PartNo = @PartNo AND s.IsActive = 1 AND s.SupplierCode IN (@SupplierCode, N'')
             ORDER BY CASE WHEN s.SupplierCode = N'' THEN 1 ELSE 0 END;
        IF @Pack IS NULL OR @Pack <= 0 THROW 54398, 'No packing spec for this part: declare it or pass PackQty.', 1;
        SET @Count = CONVERT(int, CEILING(@Uncovered / @Pack));
        IF @Count > 5000 THROW 54399, 'PackQty is too small: more than 5000 labels for one line.', 1;

        EXEC MES.usp_FVN_AllocateSupplierId5 @SupplierCode = @SupplierCode, @SupplierId5 = @SupplierId5 OUTPUT;
        EXEC MES.usp_FVN_AllocateItemId5 @SiteCode = @SiteCode, @PartNo = @PartNo, @ItemId5 = @ItemId5 OUTPUT;
        SET @BaseLot = CONVERT(char(6), @IssueDate, 12) + @SupplierId5 + @ItemId5
                     + CONVERT(varchar(20), @POId) + N'-' + CONVERT(varchar(20), @PurchaseOrderLineId);
        /* The label number (Stt, migration 214) counts EVERY LOT of the line, cancelled included: continue after the last one. */
        SELECT @K = COUNT(*) + 1 FROM MES.FVN_ComponentLot WHERE PurchaseOrderLineId = @PurchaseOrderLineId;
        DECLARE @Made int = 0;
        WHILE @Made < @Count
        BEGIN
            SET @LotNo = @BaseLot + N'-' + CONVERT(nvarchar(10), @K);
            IF EXISTS (SELECT 1 FROM MES.FVN_ComponentLot WHERE LotNo = @LotNo) BEGIN SET @K += 1; CONTINUE; END;
            IF LEN(@LotNo) > 120 THROW 54400, 'Generated component LOT exceeds 120 characters.', 1;
            SET @LotQty = CASE WHEN @Made < @Count - 1 THEN @Pack ELSE @Uncovered - @Pack * (@Count - 1) END;
            SET @Qr = N'FVN1|' + @LotNo;
            INSERT MES.FVN_ComponentLot (PurchaseOrderLineId, SiteCode, PartNo, SupplierCode, LotNo, LotIssueDate, IssuedQty, QrPayload)
            VALUES (@PurchaseOrderLineId, @SiteCode, @PartNo, @SupplierCode, @LotNo, @IssueDate, @LotQty, @Qr);
            SET @ComponentLotId = SCOPE_IDENTITY();
            IF @NewFirstLotId IS NULL SET @NewFirstLotId = @ComponentLotId;
            INSERT MES.FVN_MaterialLot (SiteCode, PartNo, LotNo, LotType, SupplierLotNo, SupplierCode, LotStatus, SourceSystem, SourceReference)
            VALUES (@SiteCode, @PartNo, @LotNo, 'RAW', @LotNo, @SupplierCode, 'BLOCKED', 'MES', N'COMPONENT_PO:' + CONVERT(nvarchar(30), @ComponentLotId));
            SET @MaterialLotId = SCOPE_IDENTITY();
            UPDATE MES.FVN_ComponentLot SET MaterialLotId = @MaterialLotId WHERE ComponentLotId = @ComponentLotId;
            SET @K += 1; SET @Made += 1;
        END;

        EXEC MES.usp_FVN_ComponentPo_RefreshStatus @PurchaseOrderId = @POId, @ActorCode = @ActorCode;
        SELECT @Status = Status FROM MES.FVN_ComponentPurchaseOrder WHERE PurchaseOrderId = @POId;
        SET @Ev = LEFT(CONCAT(N'Line ', @LineNo, N' cap them ', CONVERT(nvarchar(40), @Uncovered), N' (', @Count, N' tem x ',
                   CONVERT(nvarchar(40), @Pack), N'; thu hoi ', @Replaced, N' tem chua nhan; mo lai thieu=', @ReopenShortClosed,
                   N'; them=', CONVERT(nvarchar(40), @ExtraQty), N'): ', @Reason), 500);
        INSERT MES.FVN_ComponentPoWorkflowEvent (PurchaseOrderId, ProcessCode, FromStatus, ToStatus, ActionName, Reason, ActorCode, CorrelationId)
        VALUES (@POId, 'MES_COMPONENT_PO', @StatusCode, MES.fn_FVN_ComponentPoStatusCode(@Status), 'LINE_REISSUE', @Ev, @ActorCode, @CorrelationId);
        COMMIT TRANSACTION;

        SELECT c.ComponentLotId, c.MaterialLotId, c.LotNo, c.QrPayload, c.IssuedQty, p.[LineNo], p.PartNo, p.PartDescription,
               MES.fn_FVN_ComponentPoStatusCode(@Status) AS PoStatusCode
          FROM MES.FVN_ComponentLot c JOIN MES.FVN_ComponentPurchaseOrderLine p ON p.PurchaseOrderLineId = c.PurchaseOrderLineId
         WHERE c.PurchaseOrderLineId = @PurchaseOrderLineId AND c.ComponentLotId >= @NewFirstLotId
         ORDER BY c.ComponentLotId;
    END TRY
    BEGIN CATCH
        IF XACT_STATE() <> 0 ROLLBACK TRANSACTION;
        THROW;
    END CATCH;
END;
GO
IF EXISTS (SELECT 1 FROM sys.key_constraints WHERE name = N'UQ_MES_FVN_ComponentLot_LotTem' AND parent_object_id = OBJECT_ID(N'MES.FVN_ComponentLot'))
    ALTER TABLE MES.FVN_ComponentLot DROP CONSTRAINT UQ_MES_FVN_ComponentLot_LotTem;
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_MES_FVN_ComponentLot_Qr' AND object_id = OBJECT_ID(N'MES.FVN_ComponentLot'))
    DROP INDEX UX_MES_FVN_ComponentLot_Qr ON MES.FVN_ComponentLot;
IF EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_MES_FVN_ComponentLot_MaterialLot' AND object_id = OBJECT_ID(N'MES.FVN_ComponentLot'))
    DROP INDEX IX_MES_FVN_ComponentLot_MaterialLot ON MES.FVN_ComponentLot;
IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE name = N'UQ_MES_FVN_ComponentLot_Lot' AND parent_object_id = OBJECT_ID(N'MES.FVN_ComponentLot'))
    ALTER TABLE MES.FVN_ComponentLot ADD CONSTRAINT UQ_MES_FVN_ComponentLot_Lot UNIQUE (LotNo);
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'UX_MES_FVN_ComponentLot_MaterialLot' AND object_id = OBJECT_ID(N'MES.FVN_ComponentLot'))
    EXEC(N'CREATE UNIQUE INDEX UX_MES_FVN_ComponentLot_MaterialLot ON MES.FVN_ComponentLot (MaterialLotId) WHERE MaterialLotId IS NOT NULL;');
IF COL_LENGTH(N'MES.FVN_ComponentLot', N'TemNo') IS NOT NULL
    EXEC(N'ALTER TABLE MES.FVN_ComponentLot DROP COLUMN TemNo;');
IF OBJECT_ID(N'MES.usp_FVN_ComponentLot_IssueTem', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_ComponentLot_IssueTem;
DELETE FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '221';
GO
