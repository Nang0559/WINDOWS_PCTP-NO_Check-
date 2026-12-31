/*
 Migration 454: hàng đợi đề xuất cấp NO_TRACK (sản xuất gửi, kho Linh kiện xử lý).
 Chỉ THÊM bảng và thủ tục; không sửa đối tượng hay dữ liệu cũ. Không tạo chứng từ kho, không đụng tồn.
 Cố ý không FK sang bảng nhu cầu: đồng bộ NO_TRACK (449/451) được phép xóa / sinh lại dòng nhu cầu.
 Trạng thái "chờ xử lý" tính từ số còn thiếu hiện tại: cấp đủ thì đề xuất tự rời danh sách.
*/
SET NOCOUNT ON; SET XACT_ABORT ON; SET ANSI_NULLS ON; SET QUOTED_IDENTIFIER ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64540, N'Migration 454 chỉ chạy trong FVN_PCTP.', 1;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '451') THROW 64540, N'Cần migration 451 trước 454.', 1;
GO
IF OBJECT_ID(N'MES.FVN_NoTrackProposal', N'U') IS NULL
CREATE TABLE MES.FVN_NoTrackProposal
(
    ProposalId           bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_FVN_NoTrackProposal PRIMARY KEY,
    SiteCode             nvarchar(30)  NOT NULL,
    ProductionPlanLineId bigint        NOT NULL,
    RequestedBy          nvarchar(100) NOT NULL,
    RequestedAtUtc       datetime2(0)  NOT NULL CONSTRAINT DF_FVN_NoTrackProposal_At DEFAULT (SYSUTCDATETIME()),
    CONSTRAINT UQ_FVN_NoTrackProposal_PlanLine UNIQUE (ProductionPlanLineId)
);
GO
IF OBJECT_ID(N'MES.FVN_NoTrackProposalLine', N'U') IS NULL
CREATE TABLE MES.FVN_NoTrackProposalLine
(
    ProposalId            bigint         NOT NULL CONSTRAINT FK_FVN_NoTrackProposalLine_H REFERENCES MES.FVN_NoTrackProposal (ProposalId),
    ComponentDemandLineId bigint         NOT NULL,
    ComponentPartNo       nvarchar(100)  NOT NULL,
    RequestedQty          decimal(19,6)  NOT NULL,
    UomCode               nvarchar(40)   NULL,
    BomPath               nvarchar(2000) NULL,
    CONSTRAINT PK_FVN_NoTrackProposalLine PRIMARY KEY (ProposalId, ComponentDemandLineId)
);
GO
IF OBJECT_ID(N'MES.usp_FVN_NoTrackProposal_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_NoTrackProposal_Create;
GO
CREATE PROCEDURE MES.usp_FVN_NoTrackProposal_Create
    @SiteCode nvarchar(30), @ProductionPlanLineId bigint, @ActorCode nvarchar(100)
AS
BEGIN
    SET NOCOUNT ON; SET XACT_ABORT ON;
    IF NULLIF(LTRIM(RTRIM(@SiteCode)), N'') IS NULL OR @ProductionPlanLineId IS NULL OR NULLIF(LTRIM(RTRIM(@ActorCode)), N'') IS NULL
        THROW 64541, N'Site, dòng kế hoạch và người gửi là bắt buộc.', 1;

    DECLARE @Line TABLE (ComponentDemandLineId bigint PRIMARY KEY, ComponentPartNo nvarchar(100), Qty decimal(19,6),
                         UomCode nvarchar(40), BomPath nvarchar(2000));
    DECLARE @Id bigint, @Already bit = 0;
    BEGIN TRANSACTION;
        INSERT @Line
        SELECT dl.ComponentDemandLineId, dl.ComponentPartNo, dl.NetRequiredQty - dl.IssuedQty, dl.UomCode, e.PathText
        FROM MES.FVN_ComponentDemandHeader dh
        JOIN MES.FVN_ComponentDemandLine dl ON dl.ComponentDemandId = dh.ComponentDemandId
        CROSS APPLY (SELECT TOP (1) x.PathText FROM MES.FVN_ComponentDemandExpansion x
                     WHERE x.ComponentDemandId = dl.ComponentDemandId AND x.ComponentPartNo = dl.ComponentPartNo
                       AND x.Disposition = 'NO_TRACK_LEAF' ORDER BY x.NodeNo) e
        WHERE dh.SiteCode = @SiteCode AND dh.ProductionPlanLineId = @ProductionPlanLineId
          AND dh.Status IN ('OPEN','PARTIAL') AND dl.NetRequiredQty - dl.IssuedQty > 0;
        IF NOT EXISTS (SELECT 1 FROM @Line)
            THROW 64542, N'Không có linh kiện NO_TRACK nào để đề xuất. Nếu còn dòng "chưa đồng bộ", bấm CẬP NHẬT PHÂN LOẠI trước.', 1;

        SELECT @Id = ProposalId FROM MES.FVN_NoTrackProposal WITH (UPDLOCK, HOLDLOCK)
        WHERE ProductionPlanLineId = @ProductionPlanLineId;
        IF @Id IS NULL
        BEGIN
            INSERT MES.FVN_NoTrackProposal (SiteCode, ProductionPlanLineId, RequestedBy)
            VALUES (@SiteCode, @ProductionPlanLineId, @ActorCode);
            SET @Id = SCOPE_IDENTITY();
        END
        ELSE
        BEGIN
            SET @Already = 1;
            UPDATE MES.FVN_NoTrackProposal SET RequestedBy = @ActorCode, RequestedAtUtc = SYSUTCDATETIME() WHERE ProposalId = @Id;
            DELETE MES.FVN_NoTrackProposalLine WHERE ProposalId = @Id;
        END;
        INSERT MES.FVN_NoTrackProposalLine (ProposalId, ComponentDemandLineId, ComponentPartNo, RequestedQty, UomCode, BomPath)
        SELECT @Id, ComponentDemandLineId, ComponentPartNo, Qty, UomCode, BomPath FROM @Line;
    COMMIT;
    SELECT @Id AS ProposalId, @Already AS AlreadySent, (SELECT COUNT(*) FROM @Line) AS LineCount;
END
GO
IF OBJECT_ID(N'MES.usp_FVN_NoTrackProposal_ListPending', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_NoTrackProposal_ListPending;
GO
CREATE PROCEDURE MES.usp_FVN_NoTrackProposal_ListPending
    @SiteCode nvarchar(30)
AS
BEGIN
    SET NOCOUNT ON;
    SELECT h.ProposalId, h.ProductionPlanLineId, p.PlanNo, ISNULL(pl.ProductionDate, p.PlanDate) AS ProductionDate,
           pl.ProductionLineCode, pl.ProductPartNo, c.LineCount,
           STUFF((SELECT N'; ' + d.ComponentPartNo + N' x ' + CONVERT(nvarchar(30), CONVERT(float, d.NetRequiredQty - d.IssuedQty))
                  FROM MES.FVN_NoTrackProposalLine s
                  JOIN MES.FVN_ComponentDemandLine d ON d.ComponentDemandLineId = s.ComponentDemandLineId
                  WHERE s.ProposalId = h.ProposalId AND d.NetRequiredQty - d.IssuedQty > 0
                  ORDER BY d.ComponentPartNo
                  FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'') AS Parts,
           h.RequestedBy, h.RequestedAtUtc, v.VoucherId AS OpenVoucherId, v.VoucherNo AS OpenVoucherNo
    FROM MES.FVN_NoTrackProposal h
    JOIN MES.FVN_ProductionPlanLine pl ON pl.ProductionPlanLineId = h.ProductionPlanLineId
    JOIN MES.FVN_ProductionPlan p ON p.ProductionPlanId = pl.ProductionPlanId AND p.Status NOT IN ('CANCELLED','CLOSED')
    CROSS APPLY (SELECT COUNT(*) AS LineCount
                 FROM MES.FVN_NoTrackProposalLine s
                 JOIN MES.FVN_ComponentDemandLine d ON d.ComponentDemandLineId = s.ComponentDemandLineId
                 JOIN MES.FVN_ComponentDemandHeader dh ON dh.ComponentDemandId = d.ComponentDemandId AND dh.Status IN ('OPEN','PARTIAL')
                 WHERE s.ProposalId = h.ProposalId AND d.NetRequiredQty - d.IssuedQty > 0) c
    OUTER APPLY (SELECT TOP (1) w.VoucherId, w.VoucherNo FROM MES.FVN_WhComponentVoucher w
                 WHERE w.ProductionPlanLineId = h.ProductionPlanLineId AND w.VoucherType = 'NO_TRACK_ISSUE' AND w.Status <> 'POSTED_FULL'
                 ORDER BY w.VoucherId DESC) v
    WHERE h.SiteCode = @SiteCode AND c.LineCount > 0
    ORDER BY h.RequestedAtUtc;
END
GO
IF DATABASE_PRINCIPAL_ID(N'MES_Operator') IS NOT NULL
BEGIN
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_NoTrackProposal_Create TO MES_Operator;
    GRANT EXECUTE ON OBJECT::MES.usp_FVN_NoTrackProposal_ListPending TO MES_Operator;
END;
IF NOT EXISTS (SELECT 1 FROM MES.FVN_SchemaMigration WHERE MigrationVersion = '454')
    INSERT MES.FVN_SchemaMigration (MigrationVersion, MigrationName) VALUES ('454', N'NO_TRACK proposal queue (production to component warehouse)');
GO
