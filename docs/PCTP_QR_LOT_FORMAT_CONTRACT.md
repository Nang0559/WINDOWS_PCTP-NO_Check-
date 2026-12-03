# PCTP QR LOT format — confirmed business contract

Status: V1 business field layout confirmed by the operator on 2026-10-30; dynamic layouts are governed by the published MES LOT Layout catalog (migrations 163–169). This document defines the V1 fixture and the cross-version parser contract.

## 1. QR envelopes

### Tem tổng — 6 colon-separated fields

```text
LOTNO_TEM_TONG:MA_HANG:NGAY_SX:SO_LUONG_TEM:SO_THU_TU_MA_PHIEU:MA_PHIEU
2610300027230077170007512000:2210A-K2C-V000:30/10/2026:2000:2:A010000000059140
```

| Field | Meaning | Example |
|---|---|---|
| 1 | LOTNO token | `2610300027230077170007512000` |
| 2 | Item code | `2210A-K2C-V000` |
| 3 | Manufacturing date, dd/MM/yyyy | `30/10/2026` |
| 4 | Label quantity | `2000` |
| 5 | Sequence number belonging to the `A…` slip code (`SoPhieuTong` in the legacy model) | `2` |
| 6 | Slip code (`MaPhieu`) | `A010000000059140` |

### Tem hộp — 4 colon-separated fields

```text
LOTNO_TEM_HOP:MA_HANG:NGAY_SX:SO_LUONG
```

The box label uses its own serial and quantity suffix in the LOTNO token. Warehouse receipt uses the total label; warehouse issue/delivery uses the box label. The quantity used for a box issue is the quantity field of that box QR, not the total-label quantity.

## 1.1 Independent identity domains — do not conflate them

The operator confirmed that field 5 and field 6 together identify the receiving slip/label reference:

- Field 6 (`MaPhieu`) is the `A…` slip code.
- Field 5 (`SoPhieuTong`) is the sequence number associated with that `A…` code.
- The receiving reference key is `MaPhieu:SoPhieuTong`, for example `A010000000059140:2`.
- This sequence is **not** the daily label sequence embedded in LOTNO positions 21–24 (the example value `0751`).
- LOTNO's daily sequence distinguishes printed LOT/label tokens; it must never replace either part of the slip reference key.
- Conversely, the slip reference key must never be used to derive or replace the canonical stock LOT identity resolved from the published layout (20 characters for V1).

The legacy property name `SoPhieuTong` is retained for compatibility, but its business meaning in this six-field QR is specifically the sequence number associated with `MaPhieu`, not the daily LOTNO sequence and not a count of labels on the slip.

## 2. LOTNO token layout

The operator-confirmed total-label example is exactly 28 characters:

| 1-based positions | Length | Value | Meaning |
|---|---:|---|---|
| 1–6 | 6 | `261030` | Production date, YYMMDD |
| 7–11 | 5 | `00272` | Product code |
| 12 | 1 | `3` | Production shift |
| 13 | 1 | `0` | Gear |
| 14–16 | 3 | `077` | Production line |
| 17–20 | 4 | `1700` | Department code |
| 21–24 | 4 | `0751` | Daily label sequence |
| 25–28 | 4 | `2000` | Quantity encoded in LOTNO |

For V1, the canonical stock LOT identity is the first 20 characters:

```text
26103000272300771700
```

The final 8 characters (daily label sequence + embedded quantity) distinguish a printed label, not a different stock LOT. Never use the complete printed label token as a separate stock LOT identity when matching total and box labels. For V1, the 20-character base consists of YYMMDD (6) + ItemId5 (5) + ShiftCode (2: shift + gear) + LineCode (3) + DepartmentCode (4). For later GENERATED layouts, the LOT length and segment positions come from the published Site + LotType + production-date layout; do not assume 20 characters or fixed offsets. The printed label suffix remains counter(4) + quantity(4), independent of LOT length. EXTERNAL LOTs remain opaque and are not parsed as GENERATED layouts.

## 2.1 Separate LOT identity for purchased components

Purchased-component LOTs are not forced into the 20-character production LOT
layout. They preserve supplier identity and use this semantic composition:

```text
YYMMDD + SupplierId5 + ItemId5 + DocNo
```

- `SupplierCode` replaces the legacy Bravo field name `Code0`. It remains the exact
  IFS `SUPPLIER_ID` business key, including alphanumeric values; it is not a free-text alias.
- `SupplierId5` is a separate FVN_PCTP-generated five-character identity mapped uniquely
  to `SupplierCode`; it is the token embedded in the component LOT.
- `ItemId5` is a stable five-character MES identity mapped to the IFS
  `(SiteCode, PartNo)`. Existing Bravo QR item codes are preserved as legacy
  mappings; new identities are allocated once and reused.
- `DocNo` is the receipt/request document number that provides the source
  document trace.
- Component LOT length is variable and is validated against the 120-character
  storage limit. SupplierCode must already exist in the synchronized IFS
  supplier master before a new component LOT is generated.

This is a separate LOT family from production/finished goods. Never inject
SupplierCode into production LOTs, and never drop it from purchased-component
LOTs. FVN_PCTP owns a numeric identity key and a stable five-character `SupplierId5` in
`MES.FVN_SupplierIdentity`; the exact IFS SupplierCode is retained as its source key.
SQL generation is centralized in `MES.usp_FVN_BuildComponentLotNo`;
applications must not concatenate this format independently. Production/finished LOTs are generated separately by `MES.usp_FVN_BuildProductionLotNo` after validating the active `dbo.FVN_ProductionLine` and `dbo.FVN_ProductionDepartment` mapping. Their code lengths are ShiftCode=2 (shift + gear), LineCode=3, DepartmentCode=4.

## 3. Customer Gear validation

- HVN: Gear must be `0`.
- YMVN: Gear must be one of `1`–`5`, mapped as `1=A, 2=B, 3=C, 4=D, 5=E`.
- Do not infer a missing Gear or silently translate unsupported values.

## 4. Stock workflow invariants

1. Receiving/import uses the total label.
2. Issue/delivery uses the box label.
3. Total and box labels must resolve to the same canonical stock LOT identity using the stored/published layout (V1 resolves to 20 characters).
4. Item code and production date must also match the receiving LOT record.
5. Issue quantity comes from the box QR's explicit quantity field and must not exceed eligible stock in that LOT.
6. FIFO, when applicable, is evaluated only among eligible stock rows inside the already-resolved LOT. It cannot switch to another LOT.
7. Invalid length/characters, invalid date, invalid customer Gear, mismatched item/date/LOT identity, duplicate/replayed label, shortage, or failed transaction must not create partial stock/ledger mutations.

## 5. Operator-confirmed matching box-label fixture

The operator-confirmed real box QR is:

```text
2610300027230077170007520020:2210A-K2C-V000:30/10/2026:20
```

Its four fields are LOTNO token, item code, manufacturing date, and box quantity. The LOTNO token is exactly 28 characters. Its first 20 characters match the total-label token:

| Label | LOTNO token | First 20 characters (stock LOT identity) | Quantity |
|---|---|---|---:|
| Total | `2610300027230077170007512000` | `26103000272300771700` | 2000 |
| Box | `2610300027230077170007520020` | `26103000272300771700` | 20 |

Therefore, the supplied total and box labels are a valid matching fixture for the confirmed LOT identity. There is no outstanding QR-sample discrepancy. The box issue quantity is 20, taken from field 4 of the box QR.

## 6. Test layers and production boundary

- Contract tests validate the field positions, 20-character identity, the exact operator-confirmed total/box QR pair, customer Gear mapping, and malformed-token rejection.
- Production parser tests must execute the compiled production `QRCodeParser` and verify its parsed fields.
- A contract-oracle test is not proof that production receiving/export services normalize the LOT correctly.
- `QRCodeParser` preserves the printed token in `RawLotNoSL` and `RawQr`, and exposes the canonical layout-resolved LOT in `LotNo` / `RawLotNo`. With no published catalog, compatibility is deliberately limited to V1 bare LOT (20 digits) and V1 printed token (28 digits); if a catalog exists but cannot resolve a token, parsing fails closed rather than truncating to 20.
- `ParseTachLotQr` strips the quantity suffix by comparing the numeric tail with the quantity field; it no longer branches on a 27-character LOT length. If the suffix cannot be proven, it rejects the scan instead of guessing.
- Full acceptance additionally requires isolated SQL Server tests for receiving with total labels, issue with box labels, shared LOT reconciliation, shortage/rollback/replay/concurrency, and cleanup; then a real Windows UI journey. Do not mark G6 PASS from parser/unit tests alone.


### Confirmed production integration gap (not a QR-data blocker)

Source inspection of `QRCodeInfo`, `QRCodeParser.ParseQRCode`, `NhapTpReceivingService.NhapTpVaoSlot`, and `QRCodeWorkflowAdapter` found two concrete issues:

1. `QRCodeInfo.RawLotNoSL` defaults to an empty string. `ParseQRCode` currently sets `LotNo` and `RawLotNo`, but does not set `RawLotNoSL`. In the no-`matchedPhieu` receiving path, `RawLotNoSL ?? RawLotNo ?? LotNo` selects the non-null empty string; `StripCounterAndQty` returns it unchanged. The resulting LOT is empty and receiving fails with "Không xác định được LOT."
2. `QRCodeWorkflowAdapter.BuildReceivingRequest` and `BuildCustomerDeliveryRequest` copy `qr.LotNo` directly. The parser currently leaves that property as the full 28-character printed token, while the confirmed stock key is 20 characters. This can send the wrong LOT key into the central stock movement path.

The parser/adapter contract is now implemented: preserve the printed token in `RawLotNoSL` and `RawQr`, while exposing the layout-normalized LOT in `LotNo`; both stock movement adapters consume `qr.LotNo`. The receiving service's legacy non-empty fallback still requires a separate runtime verification.

Production parser and adapter contract tests now assert raw-token preservation and canonical V1 LOT mapping. Dynamic V2 behavior still requires a catalog-backed test fixture plus SQL Server integration coverage and a Windows end-to-end journey.
