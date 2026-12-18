/* Chạy TRƯỚC 369: đếm số lần mỗi neo xuất hiện trong định nghĩa đang chạy. Mỗi dòng phải ra 1. Chỉ đọc. */
DECLARE @fg nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_FgHU_SplitMulti',N'P'));
DECLARE @cp nvarchar(max)=OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_ComponentTem_Split',N'P'));
SELECT v.Proc_,v.Anchor,(LEN(v.Def)-LEN(REPLACE(v.Def,v.Anchor,N'')))/NULLIF(LEN(v.Anchor),0) AS Occurrences
FROM (VALUES
 (N'FG',@fg,N'DECLARE @HuId bigint,@PartNo nvarchar(100),'),
 (N'FG',@fg,N'SELECT @HuId=h.HandlingUnitId FROM MES.FVN_HandlingUnit h WITH(UPDLOCK,HOLDLOCK) WHERE h.SiteCode=@SiteCode AND h.QrPayload=@SourceQrPayload;'),
 (N'FG',@fg,N'@TgtHu bigint,@TgtLine bigint;'),
 (N'FG',@fg,N'DECLARE @Tem362 int; EXEC MES.usp_FVN_Tem_NextTemNo @SiteCode=@SiteCode,@LotCode=@LotNo,@TemNo=@Tem362 OUTPUT; SET @Qr=COALESCE(MES.ufn_FVN_BuildTemQr(''FG'',@LotNo,@Tem362),@Qr);'),
 (N'FG',@fg,N'CreatedBy,SealedBy,SealedAtUtc)'),
 (N'FG',@fg,N'VALUES(@Uid,@SiteCode,@Code,@Qr,''BOX'',''SEALED'',@ActorCode,@ActorCode,SYSUTCDATETIME());'),
 (N'COMP',@cp,N'DECLARE @HuId bigint, @HuSite nvarchar(30), @HuStatus varchar(16), @Container nvarchar(80);'),
 (N'COMP',@cp,N'SELECT @HuId = HandlingUnitId, @HuSite = SiteCode, @HuStatus = HandlingUnitStatus, @Container = ContainerCode'),
 (N'COMP',@cp,N'DECLARE @i int = 1, @qty decimal(19,6), @uid uniqueidentifier, @child bigint;'),
 (N'COMP',@cp,N'SET @uid = NEWID();'),
 (N'COMP',@cp,N'QrPayload, HandlingUnitType, HandlingUnitStatus, CreatedBy, SealedBy, SealedAtUtc)'),
 (N'COMP',@cp,N'N''FVN-HU:'' + CONVERT(nvarchar(36), @uid), ''BOX'', ''SEALED'', @Actor, @Actor, SYSUTCDATETIME());')
) v(Proc_,Def,Anchor);
