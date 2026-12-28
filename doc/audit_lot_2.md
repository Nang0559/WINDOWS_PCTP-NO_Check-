# Audit Lô 2: gộp/tách HU

## Tóm tắt
- Có 6 HIGH, 7 MEDIUM, 1 LOW. Chưa xếp CRITICAL vì một số rủi ro tồn kho còn phụ thuộc đối tượng ngoài gói.
- Lỗi chắc chắn từ code: tách giao HU nhiều LOT bị hủy khi có từ 3 phần đầu ra (L2-05).
- Rủi ro cần kiểm trước: HU đầu ra của chứng từ DRAFT đã `SEALED`, và lúc ghi sổ không thấy kiểm lại HU nguồn (L2-01 đến L2-03).
- Quy cách đóng gói giữa App và SQL lấy từ hai bảng khác nhau (L2-06).
- Đọc tĩnh, không chạy SQL, build hay test. Thiếu migration 300/302/365/380, `CartonMergeRules` và nhiều proc.

## Bảng phát hiện
| Mã | File/Object | Mức độ | Vấn đề | Dòng/Bằng chứng | Fix ngắn |
|---|---|---|---|---|---|
| L2-01 | CreateOutput (378), reader tồn HU | HIGH | HU đầu ra được tạo `SEALED` khi chứng từ còn DRAFT, trong khi nguồn chưa khóa. Đầu ra có thể được chọn để xuất, làm số lượng xuất hiện hai lần. | 378:151; 235:131 chỉ lọc `SEALED`; 389:20-27 không xét lifecycle | Reader loại HU lifecycle `CREATED`. Không đổi trạng thái vật lý đơn lẻ vì AddLine/AddOutputLot đang đòi `SEALED`. |
| L2-02 | `HandlingUnitOperation_Post` | HIGH | Post chỉ so `PackedQty`, không trừ lượng đã xuất/WIP. Điều kiện "thùng còn nguyên" thấy ở UI. | 299:167-177; FormTachTemLinhKien.cs:261. Chưa thấy proc Transition/ResolveQr | Trong Post, khóa dòng nguồn, yêu cầu `IN_STOCK`, chưa xuất và chưa bị giữ. |
| L2-03 | Trigger 411 | HIGH | Chặn lúc ghi sổ dựa vào event `SPLIT_OUT/MERGE_OUT`, nhưng luồng Post trong gói không ghi event nào. DRAFT lập trước khi xuất CORQ có thể vẫn ghi sổ được. | 411:30; 299:230-253. Cần kiểm proc Transition | Đưa kiểm tra CORQ chưa trả vào thẳng Post. |
| L2-04 | `DraftMergeTopUp` ↔ 361/363 | HIGH | Ghép bù cùng LOT còn phần dư: App tạo 2 đầu ra, SQL chỉ cho 2 đầu ra khi 2 LOT khác nhau, nên lỗi sau khi đã in tem. | Service:342-344; 361:19-25. 363:12 còn chặn mọi ghép một LOT nếu 365 chưa thay | Chốt nghiệp vụ, rồi sửa Post hoặc chặn ở App trước khi in. |
| L2-05 | FormTachLotGiaoHang | HIGH | Đòi đúng 2 đầu ra, trong khi mỗi LOT lấy đi là một phần, cộng phần còn lại. Lấy một phần của 2 LOT ra 3 phần và luôn bị hủy. | 391-416 và 436 | `if (draft.Outputs.Count != parts.Count)` |
| L2-06 | `ResolvePackQty` ↔ 362/372 | HIGH | App dùng `FVN_PackagingSpec.UnitsPerCarton`, SQL dùng `MAX(FVN_ComponentPackSpec.PackQty)`. Hai bên có thể chấp nhận/từ chối khác nhau. Comment "cùng nguồn" không đúng với các file trong gói. | Service:571-581; 362:29-32; 372:131-133, 231-233 | Một hàm SQL quy cách dùng chung cho App, AddLine, trigger và Post. |
| L2-07 | Post guard 362 | MEDIUM | Chặn vượt quy cách chỉ xét đầu ra nhiều LOT. Ghép cùng LOT vượt quy cách lọt ở SQL (App có chặn). Cần kiểm 365. | 362:37-39; Service:259 | Áp điều kiện tổng cho cả đầu ra một LOT của MERGE. |
| L2-08 | `DraftMergeTopUp` ↔ 372 | MEDIUM | App ghi cho phép thùng nhiều LOT, SQL đòi mỗi HU nguồn đúng một LOT (63157). | Service:325-326, 342; 372:111-118 | Chặn sớm ở App, nói rõ phải tách trước. |
| L2-09 | Màn tách FG và linh kiện | MEDIUM | Sau khi tách, nút in lại vẫn gửi QR nguồn đã RETIRED. Chưa thấy proc in có chặn không. | FormTachLotGiaoHang.cs:589-596; FormTachTemLinhKien.cs:547-552 | Proc `LabelPrint_Request` từ chối HU RETIRED/VOID; UI khóa nút. |
| L2-10 | FormHandlingUnitPacking | MEDIUM | Tạo HU và AddLot không chung transaction. QR chốt một LOT và SL ban đầu, nhưng nút thêm LOT vẫn đổi nội dung HU OPEN. | 156-185, 192-222. Chưa thấy proc AddLot | Gộp một transaction; bỏ nút thêm hoặc phát hành QR lúc Seal. |
| L2-11 | `vw_FVN_HandlingUnitLabel` | MEDIUM | Chuỗi LOT ép số lượng về `bigint` (mất phần thập phân) và cắt ở 600 ký tự. | 389:53-56 | Giữ decimal; báo lỗi khi quá dài. |
| L2-12 | AddOutputLot | MEDIUM | SQL còn đòi cờ `MULTILOT_HU_MODE=ALLOW`, App ghi không còn cờ. Nếu cờ là BLOCK thì ghép khác LOT lỗi. | 308:159-160; Service:37 | Kiểm giá trị cờ và định nghĩa proc đang chạy. |
| L2-13 | HuLifecycleService | LOW | Lineage gồm cả chứng từ DRAFT/CANCELLED. | 61-66 | Lọc `op.OperationStatus='POSTED'`. |
| L2-14 | 3 file Test | MEDIUM | Chỉ so chuỗi mã nguồn. Không phủ 361, 363, 367, 378, 389, 390, 411. Test tách nhiều LOT không bắt được L2-05. Test ghép FG vẫn qua dù màn hình gọi proc đã bỏ (A3). | 3 file trong `PCTP.QC.Tests` | Thêm test tích hợp SQL cho L2-01 đến L2-05. |

## Kiểm chứng trên bản sao FVN_PCTP

### Ca 1: HU đầu ra DRAFT và khóa HU nguồn (L2-01)
UAT: lập chứng từ tách, dừng ở màn xem trước tem. Ở phiên khác, thử xuất HU đầu ra và HU nguồn.
```sql
SELECT o.OperationId, x.LineRole, h.HandlingUnitId, h.HandlingUnitStatus,
       l.LifecycleState, f.IsFree
FROM MES.FVN_HandlingUnitOperation o
JOIN MES.FVN_HandlingUnitOperationLine x ON x.OperationId=o.OperationId
JOIN MES.FVN_HandlingUnit h ON h.HandlingUnitId=x.HandlingUnitId
LEFT JOIN MES.FVN_HandlingUnitLifecycle l ON l.HandlingUnitId=h.HandlingUnitId
LEFT JOIN MES.vw_FVN_FgCartonBalance f
       ON f.HandlingUnitId=h.HandlingUnitId AND f.MaterialLotId=x.MaterialLotId
WHERE o.OperationStatus='DRAFT';
-- Linh kiện: EXEC MES.usp_FVN_ComponentHU_ListIssueCandidates @SiteCode=N'...', @PartNo=N'...';
```
Đạt: đầu ra không xuất được và `IsFree=0`. Sau Post, nguồn `RETIRED`/`VOID` và không xuất được.

### Ca 2: quy tắc ghép đang chạy thật (L2-04, L2-06, L2-07)
```sql
SELECT CHARINDEX(N'63962',d) AS G63962, CHARINDEX(N'63964',d) AS G63964,
       CHARINDEX(N'63965',d) AS G63965, CHARINDEX(N'@outputCount>2',d) AS G361,
       CHARINDEX(N'FVN_PackagingSpec',d) AS UsesPackagingSpec
FROM (SELECT OBJECT_DEFINITION(OBJECT_ID(N'MES.usp_FVN_HandlingUnitOperation_Post')) AS d) q;

SELECT a.SiteCode, a.PartNo, a.PackQty AS SqlPack, b.UnitsPerCarton AS AppPack
FROM (SELECT SiteCode,PartNo,MAX(PackQty) PackQty FROM MES.FVN_ComponentPackSpec
      WHERE IsActive=1 GROUP BY SiteCode,PartNo) a
FULL JOIN (SELECT SiteCode,PartNo,UnitsPerCarton,
             ROW_NUMBER() OVER(PARTITION BY SiteCode,PartNo
               ORDER BY EffectiveFromUtc DESC,PackagingSpecId DESC) rn
           FROM MES.FVN_PackagingSpec
           WHERE LabelCategory='COMPONENT' AND IsActive=1
             AND EffectiveFromUtc<=SYSUTCDATETIME()
             AND (EffectiveToUtc IS NULL OR EffectiveToUtc>SYSUTCDATETIME())) b
  ON b.SiteCode=a.SiteCode AND b.PartNo=a.PartNo AND b.rn=1
WHERE (b.rn=1 OR b.rn IS NULL)
  AND (a.PackQty IS NULL OR b.UnitsPerCarton IS NULL OR a.PackQty<>b.UnitsPerCarton);
```
UAT: quy cách 100, cùng LOT, thùng gốc 60, thùng cho 70, lấy 40. Đạt: ghi sổ được (đầu ra 100 và 30), hoặc bị chặn **trước khi in** nếu nghiệp vụ không cho.

### Ca 3: xuất xen giữa DRAFT và Post (L2-02, L2-03)
UAT: lập DRAFT tách; ở phiên khác xuất HU nguồn theo CORQ, lặp lại với xuất một phần vào WIP; rồi Post. Đạt: xuất bị chặn hoặc Post bị từ chối. Truy vấn sau phải trả 0 dòng:
```sql
SELECT o.OperationId, x.HandlingUnitId, b.OpeningWipQty, b.IssuedToWipQty, b.DirectReturnedQty
FROM MES.FVN_HandlingUnitOperation o
JOIN MES.FVN_HandlingUnitOperationLine x ON x.OperationId=o.OperationId AND x.LineRole='SOURCE'
JOIN MES.vw_FVN_HandlingUnitWipBalance b
     ON b.HandlingUnitId=x.HandlingUnitId AND b.MaterialLotId=x.MaterialLotId
WHERE o.OperationStatus='POSTED'
  AND (b.OpeningWipQty+b.IssuedToWipQty-b.DirectReturnedQty>0
    OR EXISTS(SELECT 1 FROM MES.FVN_CustomerOrderPartHuIssue i
              JOIN MES.FVN_CustomerOrderPartRequestIssueLine r ON r.IssueLineId=i.IssueLineId
              WHERE i.HandlingUnitId=x.HandlingUnitId AND r.Quantity>r.ReturnedQty));
```
