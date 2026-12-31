/* Gỡ 454. Mất các đề xuất đang chờ; không ảnh hưởng chứng từ kho, nhu cầu hay tồn. */
SET NOCOUNT ON; SET XACT_ABORT ON;
IF DB_NAME() <> N'FVN_PCTP' THROW 64540, N'Chỉ chạy trong FVN_PCTP.', 1;
BEGIN TRANSACTION;
IF OBJECT_ID(N'MES.usp_FVN_NoTrackProposal_Create', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_NoTrackProposal_Create;
IF OBJECT_ID(N'MES.usp_FVN_NoTrackProposal_ListPending', N'P') IS NOT NULL DROP PROCEDURE MES.usp_FVN_NoTrackProposal_ListPending;
IF OBJECT_ID(N'MES.FVN_NoTrackProposalLine', N'U') IS NOT NULL DROP TABLE MES.FVN_NoTrackProposalLine;
IF OBJECT_ID(N'MES.FVN_NoTrackProposal', N'U') IS NOT NULL DROP TABLE MES.FVN_NoTrackProposal;
DELETE MES.FVN_SchemaMigration WHERE MigrationVersion = '454';
COMMIT;
