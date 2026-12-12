# Cấu trúc tem khách hàng theo cấu hình (Delivery.Labels)

Cách tách tem khi quét giao hàng không còn bắt buộc nằm trong code. Mỗi khách khai báo cấu trúc tem trong
`DeliveryConfigJson → Delivery.Labels` (màn hình **Customer Delivery Profile → CẤU HÌNH ĐỘNG JSON**).
Khách đổi tem → sửa JSON, không phải build lại.

* `Labels` null hoặc `"Formats": []`:
  * màn hình đọc QR cũ (không phải MES Session) giữ nguyên cách tách cứng;
  * **MES Delivery Session** (một ô quét FCC + tem khách) dùng định nghĩa mặc định `DefaultCustomerLabelSpec`
    cho khách không Gear: `FCC-6` (khi không `CoNhieuNhaMay`), `FCC-4`, `HVN-TAGGED`, `HVN`. Trước đây các khách này
    bị chặn với thông báo "Khách hàng chưa khai báo định dạng tem (Delivery.Labels)".
  * Khách `CoGear` (YMVN) vẫn phải khai báo `Labels` tường minh vì vị trí Gear phụ thuộc layout LOT.
  * Khai báo `Labels` có `Formats` luôn thay hoàn toàn định nghĩa mặc định.
* Có `Formats` → tem được tách theo cấu hình, sau đó đi vào **đúng các luồng quét cũ**
  (`ScanFCC`, `ScanFCC_SP`, `ScanFCC_TongTem`, `ScanFCC_YMVN`, `ScanHVN`, `ScanTemYamaha`).
  Cấu hình chỉ thay phần *tách chuỗi*; mapping 3 lớp mã, kiểm LOT, FIFO, số lượng… giữ nguyên.
* Không cần migration: `Delivery.Labels` nằm trong JSON đã lưu ở `MES.FVN_DeliveryCustomerProfile`.
  Khi lưu profile, `Labels` được kiểm tra (regex hỏng, thiếu trường bắt buộc, trùng tên…).

## Mô hình

* **Format**: một kiểu tem. Thử lần lượt theo thứ tự khai báo, kiểu đầu tiên khớp thắng.
  * `Role`: `FCC` (tem nhà máy) hoặc `CUSTOMER` (tem khách).
  * `Mode`: `DELIMITED` (tách theo ký tự), `REGEX` (nhóm có tên), `IDENTIFIER` (mã nhận dạng ISO 15434/MH10 như P/K/Q), `FIXED` (cắt theo vị trí).
  * `Match`: regex bảo vệ, chỉ thử định dạng này khi tem khớp (dùng khi hai kiểu cùng số trường).
  * `FieldCount` / `MinFieldCount` (DELIMITED), `Pattern` (REGEX; hoặc dự phòng cho IDENTIFIER khi máy quét làm rơi GS/RS).
* **Field**: trường chuẩn lấy từ tem. Tên chuẩn: `LotNo`, `PartNo`, `Date`, `Qty`, `Counter`, `TemCode`, `OrderNo`, `Gear`.
  * Cách lấy: `Index` (DELIMITED), `Group` (REGEX), `Identifier` (IDENTIFIER), `Start`+`Length` (FIXED).
  * Chuẩn hóa: `Trim` (mặc định bật), `RemoveSpaces`, `RemoveChars`, `Type` = `STRING` | `INT` | `DATE` (+ `Format`, ví dụ `ddMMyyyy` → lưu `yyyy-MM-dd`), `Required`.
* Trường tối thiểu: `FCC` cần `LotNo`, `PartNo`, `Qty`; `CUSTOMER` cần `PartNo`, `Qty`.
* Cách định tuyến sau khi tách:
  * `FCC` → luồng theo cờ của khách (`CoGear` → YMVN; có `Counter`/`TemCode` và không `CoNhieuNhaMay` → tem tổng; SP → SP; còn lại MP).
  * `CUSTOMER` có `OrderNo` → ghép theo PO + CustomerPartNo (kiểu thẻ Yamaha); không có `OrderNo` → ghép theo LOT/mã khách (kiểu HVN).

## Ví dụ tương đương với hành vi cứng hiện tại

### Khách kiểu HVN (nhiều nhà máy): FCC 4 trường, tem khách ≥ 5 trường

```json
"Labels": { "Formats": [
  { "Name": "FCC-4", "Role": "FCC", "Mode": "DELIMITED", "Delimiter": ":", "FieldCount": 4,
    "Fields": [
      { "Key": "LotNo",  "Index": 0 },
      { "Key": "PartNo", "Index": 1 },
      { "Key": "Date",   "Index": 2, "Required": false },
      { "Key": "Qty",    "Index": 3, "Type": "INT" } ] },
  { "Name": "HVN", "Role": "CUSTOMER", "Mode": "DELIMITED", "Delimiter": ":", "MinFieldCount": 5,
    "Fields": [
      { "Key": "LotNo",  "Index": 0 },
      { "Key": "PartNo", "Index": 1, "RemoveSpaces": true },
      { "Key": "Qty",    "Index": 3, "Type": "INT" } ] }
] }
```

### Khách tem tổng 6 trường (không nhiều nhà máy, không gear)

```json
"Labels": { "Formats": [
  { "Name": "FCC-6", "Role": "FCC", "Mode": "DELIMITED", "Delimiter": ":", "FieldCount": 6,
    "Fields": [
      { "Key": "LotNo",   "Index": 0 },
      { "Key": "PartNo",  "Index": 1, "RemoveSpaces": true },
      { "Key": "Date",    "Index": 2, "Required": false },
      { "Key": "Qty",     "Index": 3, "Type": "INT" },
      { "Key": "Counter", "Index": 4 },
      { "Key": "TemCode", "Index": 5 } ] },
  { "Name": "FCC-4", "Role": "FCC", "Mode": "DELIMITED", "Delimiter": ":", "FieldCount": 4,
    "Fields": [
      { "Key": "LotNo",  "Index": 0 },
      { "Key": "PartNo", "Index": 1 },
      { "Key": "Date",   "Index": 2, "Required": false },
      { "Key": "Qty",    "Index": 3, "Type": "INT" } ] }
] }
```

### Khách kiểu YMVN (có Gear): FCC 4 trường + thẻ Yamaha ISO 15434

```json
"Labels": { "Formats": [
  { "Name": "FCC-4", "Role": "FCC", "Mode": "DELIMITED", "Delimiter": ":", "FieldCount": 4,
    "Fields": [
      { "Key": "LotNo",  "Index": 0 },
      { "Key": "PartNo", "Index": 1 },
      { "Key": "Date",   "Index": 2, "Required": false },
      { "Key": "Qty",    "Index": 3, "Type": "INT" } ] },
  { "Name": "YMVN-CARD", "Role": "CUSTOMER", "Mode": "IDENTIFIER",
    "Pattern": "P(?<PartNo>[A-Z0-9]{14}).*?K(?<OrderNo>\\d{5}).*?Q(?<Qty>\\d{6})",
    "Fields": [
      { "Key": "PartNo",  "Identifier": "P" },
      { "Key": "OrderNo", "Identifier": "K" },
      { "Key": "Qty",     "Identifier": "Q", "Type": "INT" } ] }
] }
```

## Tem HVN có LOT riêng (khách kiểu HVN MP)

Tem khách dạng `LOT:MÃ:MÃ  <xuống dòng>REF;SL;MÃ;`, ví dụ `26121106004582:28130KWW 7403:28130KWW 7403  ⏎ zzz;100;3c4;`,
đi cùng tem FCC `LOTFCC:28130-KWW-7403-HTVG:28/11/2026:100`. LOT trên tem khách là LOT của khách, **không bằng LOT FCC**,
nên Format này chỉ lấy `PartNo` và `Qty`, không ánh xạ `LotNo` (LOT của cặp tem lấy từ tem FCC; luồng cặp tem không
bắt buộc tem khách có `LotNo`). Khai báo tường minh (tương đương mặc định):

```json
{ "Name": "HVN-TAGGED", "Role": "CUSTOMER", "Pairing": "LOT", "Mode": "REGEX",
  "Pattern": "^(?<Lot>[A-Z0-9]+):(?<Part>[A-Z0-9][A-Z0-9 \\-]*?):(?<Part2>[A-Z0-9][A-Z0-9 \\-]*?)[\\s\\u001C-\\u001F\\u0004]*(?<Ref>[^;\\s]*);(?<Qty>\\d+);(?<Code>[^;]*);?$",
  "Fields": [
    { "Key": "PartNo", "Group": "Part", "RemoveSpaces": true },
    { "Key": "Qty",    "Group": "Qty",  "Type": "INT" } ] }
```

## Khi khách đổi tem

Ví dụ khách chuyển sang tem không phân cách LOT(8) + PART(10) + NGÀY(ddMMyyyy) + SL(4): thêm một Format mới `FIXED`
lên đầu danh sách (Role `FCC` hoặc `CUSTOMER` tùy tem), giữ Format cũ bên dưới cho đến khi hết tem cũ trong kho.

```json
{ "Name": "FIXED-V2", "Role": "FCC", "Mode": "FIXED",
  "Fields": [
    { "Key": "LotNo",  "Start": 0,  "Length": 8 },
    { "Key": "PartNo", "Start": 8,  "Length": 10 },
    { "Key": "Date",   "Start": 18, "Length": 8, "Type": "DATE", "Format": "ddMMyyyy" },
    { "Key": "Qty",    "Start": 26, "Length": 4, "Type": "INT" } ] }
```

## Chưa thuộc phạm vi

* In tem khách (render) chưa làm: mô hình trên mới định nghĩa chiều **đọc/quét**. Chiều in có thể dùng lại danh sách trường chuẩn.
* Chưa có nút "thử tem" trong màn hình profile; hiện kiểm bằng `CustomerLabelSpecTests` và bước kiểm tra khi lưu JSON.
