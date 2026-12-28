# Audit Lô 1: hậu-380, LockTemNo/NextTemNo (FVN_PCTP)

**Tóm tắt**
1. Lỗi gốc: 380 hoãn xóa không bắc cầu, nên module được giữ lại có thể mất đối tượng nó đang gọi.
2. Hotfix 354A trên DB không có trong lô; 349/354A trong lô vẫn JOIN `dbo.FVN_QrPrefix`.
3. Màn ghép LOT thủ công FG đang hỏng: luôn gọi service chỉ ném `NotSupportedException`.
4. Parity 54/54 chỉ so công thức prefix cũ, chưa chứng minh TemNo không trùng.
5. Đọc tĩnh, chưa chạy SQL/test. Nguồn: 27 file của lô, lấy từ `ai/auto-fix-review` @ `982dd7d3` (upload chỉ có danh sách; kích thước khớp manifest, lệch CRLF).

| Mã | File/Object | Mức độ | Vấn đề | Dòng/Bằng chứng | Fix ngắn |
|---|---|---|---|---|---|
| A1 | 380 purge | CRITICAL | Tham chiếu từ module bị DEFER không được tính, vì nó nằm trong `@Drop` lúc dò phụ thuộc. Bảng/proc nó cần vẫn có thể bị xóa | 380: 126-145. Parity ghi 380 đã xóa `FVN_QrPrefix` trong khi `Tem_NextTemNo` còn | P1 |
| A2 | 354A, 349 `Tem_NextTemNo` | HIGH | Dựng lại DB hoặc ALTER lại sẽ tạo proc đọc bảng đã xóa (deferred name resolution, lỗi chỉ lộ khi chạy). DB đã ghi 354A thì script bỏ qua | 354A: 48; 349: 117; parity: 22 nhắc HOTFIX_354A | P2: đưa hotfix vào repo |
| A3 | `FormGhepLotThuCong` + `FgManualCombineService` | HIGH | `Replan` luôn ném lỗi, `_plan` = null, `Commit` thoát sớm: không ghép được | Form: 247, 304-305; Service: 19 | Trước mắt ẩn/khóa menu; sau đó tính kế hoạch bằng luồng `LotPlan`/HU chung |
| A4 | `LabelPlanCore` / `IssueLabels` | MEDIUM | TemNo xem trước đếm theo dòng PO, TemNo lưu là MAX+1 theo Site+LOT. Hai số lệch khi nhiều PO/dòng chung LOT | 381: `@Used+@K`; 383: 144 | App chỉ in TemNo do `IssueLabels` trả (nơi gọi ngoài lô, chưa xác minh) |
| A5 | `ComponentLot_ReceiveHandlingUnit` | MEDIUM | Nhận một phần ghi đè TemNo/QR/HU sang thùng dư: thùng đã nhận mất TemNo, số cũ không còn trên dòng LOT | 384: 417-420; Repository: 187-194 lấy TemNo theo HU | Lưu OldTemNo/NewTemNo vào bảng allocation; app đọc fallback từ đó |
| A6 | `FVN_ComponentLot` | MEDIUM | Trong lô không thấy unique `(SiteCode,LotNo,TemNo)`; chỉ dựa vào applock | 381: 42-45 chỉ unique LabelId, HandlingUnitId; 383: 131-145 | P3, sau khi ca 2 ra 0 dòng |
| A7 | Parity 354 | MEDIUM | So chuỗi `prefix+Lot+\|`; QR v3 (`FVN\|` + Base64URL JSON) không khớp. Tập LOT chỉ lấy từ `ComponentLot` | Parity: 22; `QrKindRegistry`: 248 | Thêm kiểm trùng trên ledger (ca 2) |
| A8 | Repository, 3 proc cấp phát/tồn HU | MEDIUM (cần xác minh) | Dùng `LegacySqlHuQrParameterGuard`; nếu giới hạn < 850 thì QR v3 dài bị chặn. Guard và proc nằm ngoài lô | Repository: 125, 137, 231 | Đối chiếu độ rộng proc; thống nhất 850 |
| A9 | `QrKindRegistry` | LOW | Còn mô tả nạp từ `FVN_QrPrefix`; mặc định `FormatTem` phát `FVN1\|`. Không thấy nơi gọi trong lô | 98-148 | Bỏ emit switch/`FormatTem` sau khi rà toàn repo |
| A10 | Demand Service/Repository | LOW | Còn nhánh `FVNG\|` và session context `nvarchar(40)` | Service: 104; Repository: 245-258 | Xóa nhánh legacy |
| A11 | 3 file Test | LOW | Không test hoãn xóa bắc cầu, TemNo trùng, 354A sau 380. Test 234 chỉ khóa text của bản đã bị thay | Test 380 chỉ tìm chuỗi tên đối tượng | Thêm integration test trên DB bản sao |

Về đường cấp số hiện tại: 381/383/384 không gọi `LockTemNo` mà tự lấy applock **cùng tên** `FVN_ComponentLot:<Site>:<Lot>`, rồi MAX+1. Chưa thấy lệch khóa giữa các đường này.

## Patch tối thiểu (chưa chạy thử)

**P1: 380, chèn sau `INSERT @Deferred`, trước `DELETE d FROM @Drop d`**
```sql
WHILE 1=1
BEGIN
    INSERT @Deferred(Seq,Kind,Name)
    SELECT d.Seq,d.Kind,d.Name FROM @Drop d
    WHERE NOT EXISTS(SELECT 1 FROM @Deferred y WHERE y.Seq=d.Seq)
      AND EXISTS(SELECT 1 FROM @Deferred x
                 JOIN sys.sql_modules m ON m.object_id=OBJECT_ID(x.Name)
                 WHERE CHARINDEX(PARSENAME(d.Name,1),m.definition)>0);
    IF @@ROWCOUNT=0 BREAK;
END;
```
P1 không khôi phục đối tượng đã bị xóa.

**P2: migration mới** `ALTER` `MES.usp_FVN_Tem_NextTemNo`, thay `FROM dbo.FVN_QrPrefix p` bằng
```sql
FROM (VALUES (N'FVN|'),(N'FVN1|'),(N'FVNFG|'),(N'FVNWIP|')) p(Prefix)
```
và bỏ điều kiện `p.Kind`. So với định nghĩa hotfix đang chạy trên DB trước khi áp.

**P3**
```sql
CREATE UNIQUE INDEX UX_FVN_ComponentLot_Tem ON MES.FVN_ComponentLot(SiteCode,LotNo,TemNo);
```

## 3 ca UAT/SQL trên bản sao FVN_PCTP

**Ca 1: không còn module gọi đối tượng đã mất.** Kỳ vọng 0 dòng (không bắt được SQL động).
```sql
SELECT OBJECT_SCHEMA_NAME(referencing_id) s, OBJECT_NAME(referencing_id) module, referenced_entity_name
FROM sys.sql_expression_dependencies
WHERE referenced_database_name IS NULL AND OBJECT_ID(CONCAT(ISNULL(referenced_schema_name,N'dbo'),N'.',referenced_entity_name)) IS NULL
  AND referenced_entity_name IN (N'FVN_QrPrefix',N'usp_FVN_ComponentLot_LockTemNo',N'usp_FVN_Tem_NextTemNo',
      N'usp_FVN_ComponentLot_NextTemNo',N'usp_FVN_HandlingUnit_AllocateQr',N'ufn_FVN_BuildTemQr',N'ufn_FVN_QrKind');
```

**Ca 2: TemNo không trùng.** Phát hành đồng thời từ 2 phiên, 2 PO cùng NCC/mã/ngày, rồi chạy; kỳ vọng 0 dòng.
```sql
SELECT SiteCode,LotNo,TemNo,COUNT(*) n FROM MES.FVN_ComponentLot
GROUP BY SiteCode,LotNo,TemNo HAVING COUNT(*)>1;
```

**Ca 3: nhận một phần thùng.** Sau khi nhận, thùng đã nhận và thùng dư đều phải truy được TemNo. Theo code hiện tại, `ReceivedTemNo` sẽ NULL (A5).
```sql
SELECT TOP(20) a.ComponentReceiptLineId, r.TemNo ReceivedTemNo, m.TemNo RemainderTemNo
FROM MES.FVN_ComponentReceiptHandlingUnitAllocation a
LEFT JOIN MES.FVN_ComponentLot r ON r.HandlingUnitId=a.ReceivedHandlingUnitId
LEFT JOIN MES.FVN_ComponentLot m ON m.HandlingUnitId=a.RemainderHandlingUnitId
WHERE a.SplitMode='PARTIAL' ORDER BY a.ComponentReceiptLineId DESC;
```
