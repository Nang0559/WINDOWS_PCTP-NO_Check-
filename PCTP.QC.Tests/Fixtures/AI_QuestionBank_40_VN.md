# Bộ kiểm thử PCTP AI – 40 câu hỏi nghiệp vụ tiếng Việt

**Mục đích:** kiểm tra hiểu câu hỏi, chọn đúng nguồn dữ liệu, và không bịa số liệu. Các con số thực tế phải được đọc trực tiếp từ database của Site đang đăng nhập; file này không chứa số liệu giả.

Mỗi ca gồm câu hỏi người dùng, nguồn chứng cứ bắt buộc và tiêu chí trả lời. Chỉ chuyển thành kiến thức dùng chung sau khi người phụ trách nghiệp vụ xác nhận kết quả thực tế.

## A. Tiêu hao và dự báo (Q01–Q08)

| ID | Câu hỏi thực tế | Chứng cứ / đáp án đạt yêu cầu |
|---|---|---|
| Q01 | Mã linh kiện ABC123 còn dùng được mấy ngày? | Đọc dự báo theo PartNo; hiển thị tồn PART/AVAILABLE, mức dùng/ngày, phương pháp và sai số. |
| Q02 | Những mã nào có nguy cơ hết trong tuần tới? | Xếp theo rủi ro 7 ngày; nêu rõ thiếu dữ liệu lịch sử nếu chưa đủ mẫu. |
| Q03 | Vì sao AI dự báo mã này sẽ hết hàng? | Giải thích tồn khả dụng, tiêu hao lịch sử, kế hoạch BOM chưa cấp; không dùng WIP/FG làm tồn PART. |
| Q04 | Mã này tuần vừa rồi đã tiêu hao bao nhiêu? | Tổng ISSUE thực tế đã xác nhận; loại giao dịch bị đảo và reversal row. |
| Q05 | Dự báo tiêu hao 7 ngày sai bao nhiêu phần trăm? | Chỉ chấm các cửa sổ có đủ 7 ngày thực tế không bị censor; phân biệt backfill và live score. |
| Q06 | Tại sao ngày thứ Ba không được tính vào dữ liệu học? | Nêu cờ IsCensored và bằng chứng tồn PART/AVAILABLE chạm 0 trong ngày. |
| Q07 | Lệnh cấp linh kiện sang WIP có bị tính thành tiêu hao không? | Không; COMPONENT_TO_WIP là MOVE. Chỉ ISSUE tiêu hao thực tế được tính một lần. |
| Q08 | Sau khi AI cảnh báo thiếu hàng, tôi mua bù nên không hết hàng; AI có bị trừ điểm không? | Không dùng kết quả thiếu hàng đơn thuần để phạt mô hình. Chấm lượng tiêu hao thực tế; ghi nhận can thiệp riêng nếu có. |

## B. Thiếu linh kiện, kế hoạch sản xuất và BOM (Q09–Q16)

| ID | Câu hỏi thực tế | Chứng cứ / đáp án đạt yêu cầu |
|---|---|---|
| Q09 | Trong 7 ngày tới mã linh kiện nào thiếu cho kế hoạch sản xuất? | Đọc nhu cầu BOM chưa cấp từ ProductionPlanLine và ComponentDemandLine theo Site, ngày sản xuất. |
| Q10 | Mã thành phẩm này cần những linh kiện nào? | Tra BOM hiệu lực và revision/alternative đang áp dụng; không suy đoán BOM. |
| Q11 | Cần mua thêm bao nhiêu linh kiện cho các lệnh đã chốt? | Tính phần NetRequiredQty chưa được cấp; không tính lại phần đã cấp sang WIP. |
| Q12 | Tồn PART hiện tại có đủ cho kế hoạch tuần này không? | So tồn PART/AVAILABLE với nhu cầu BOM chưa cấp; hiển thị riêng tiêu hao nền. |
| Q13 | Vì sao tồn tổng còn nhiều nhưng AI vẫn cảnh báo thiếu? | Giải thích khu vực và trạng thái tồn; WIP, FG, QUARANTINE không mặc định là tồn PART có thể cấp. |
| Q14 | Kế hoạch sản xuất nào làm phát sinh nhu cầu mã linh kiện này? | Liệt kê PlanNo, ProductionDate, ProductPartNo và số lượng BOM còn phải cấp. |
| Q15 | Lệnh đã cấp WIP nhưng chưa tiêu hao có bị yêu cầu mua lại không? | Không trừ/đếm hai lần; phân biệt tồn WIP, phần đã issue và phần còn thiếu ở PART. |
| Q16 | Nếu BOM chưa có hoặc chưa hiệu lực thì dự báo thế nào? | Trả lời rõ chưa đủ dữ liệu BOM; không tự tạo định mức thay thế. |

## C. Giao hàng và rủi ro trễ (Q17–Q24)

| ID | Câu hỏi thực tế | Chứng cứ / đáp án đạt yêu cầu |
|---|---|---|
| Q17 | Đơn giao nào có nguy cơ trễ trong 7 ngày tới? | Cần hạn giao đã chuẩn hóa và mốc hoàn tất giao hàng thực tế; nếu thiếu mốc hoàn tất thì không chấm điểm. |
| Q18 | Đơn hàng nào đã giao trễ so với ngày hẹn? | So sánh due date với actual delivery close timestamp có nguồn xác minh. |
| Q19 | Nhà cung cấp nào thường giao linh kiện trễ? | Cần lịch hẹn PO và receipt timestamp theo từng dòng PO; nêu số mẫu và tỷ lệ trễ. |
| Q20 | Đơn giao này đang vướng tồn hay vướng sản xuất? | Tách tồn FG khả dụng, lệnh sản xuất còn lại, BOM/linh kiện thiếu và cảnh báo nguồn dữ liệu. |
| Q21 | Ngày hẹn giao của mã hàng này là ngày nào? | Đọc snapshot đơn giao; nêu rõ ngày hẹn, không gọi đó là ngày giao thực tế. |
| Q22 | Thời gian trễ trung bình của các đơn đã đóng là bao nhiêu? | Chỉ tính đơn có cả due timestamp và closed/delivered timestamp đã xác nhận. |
| Q23 | AI dự báo đơn này trễ dựa vào yếu tố nào? | Hiển thị đặc trưng có nguồn: tồn FG, tiến độ lệnh, BOM thiếu, lịch sử giao thực tế. |
| Q24 | Có thể chấm đơn này là giao đúng hạn khi chưa có giờ đóng giao không? | Không; trạng thái phải là CHƯA ĐỦ BẰNG CHỨNG, không tự lấy thời gian tạo phiếu làm giờ giao. |

## D. Rủi ro NG và chất lượng (Q25–Q32)

| ID | Câu hỏi thực tế | Chứng cứ / đáp án đạt yêu cầu |
|---|---|---|
| Q25 | Công đoạn nào có nguy cơ phát sinh NG cao? | Cần lịch sử kiểm tra/NG theo công đoạn và dự báo được ghi trước khi phát sinh NG. |
| Q26 | Mã linh kiện nào có tỷ lệ NG tăng bất thường? | Đối chiếu InspectionLog/ComponentNgReturn với số lượng đã kiểm; loại dữ liệu trùng. |
| Q27 | Lô này đã có bao nhiêu báo cáo NG? | Truy theo Site, PartNo, MaterialLotId và chứng từ NG thực tế. |
| Q28 | NG này là hàng còn ở WIP hay đã tiêu hao vào sản phẩm? | Phân biệt WIP_UNCONSUMED và CONSUMED_TRACED; không tạo bút toán tồn cho CONSUMED_TRACED. |
| Q29 | Bao nhiêu linh kiện NG đã trả nhà cung cấp? | Đọc disposition RETURN_SUPPLIER và chứng từ giao trả; không gộp SCRAP/RELEASE. |
| Q30 | Tỷ lệ NG của mã này trong tháng là bao nhiêu? | Cần mẫu số kiểm tra thực tế; không lấy số phiếu NG chia cho số giao dịch xuất. |
| Q31 | AI có coi phiếu NG được mở sau khi dự báo là bằng chứng không? | Chỉ chấm nếu sự kiện NG xảy ra sau thời điểm dự báo và liên kết đúng mã/lô/công đoạn. |
| Q32 | Nếu chưa có dữ liệu kiểm tra ở công đoạn thì AI kết luận thế nào? | Nêu thiếu dữ liệu; không gán rủi ro thấp hoặc tỷ lệ 0%. |

## E. Giao dịch nhập bất thường và đảo giao dịch (Q33–Q40)

| ID | Câu hỏi thực tế | Chứng cứ / đáp án đạt yêu cầu |
|---|---|---|
| Q33 | Những giao dịch nhập nào có số lượng bất thường? | So sánh RECEIPT/RETURN/PROD_RECEIPT theo loại nghiệp vụ và lịch sử cùng mã; nêu median và số mẫu. |
| Q34 | Giao dịch nhập nào đã bị đảo sau đó? | Dựa trên ReversalOfTransactionId; liên kết reversal row với giao dịch gốc. |
| Q35 | AI đã cảnh báo giao dịch nhập này trước khi bị đảo chưa? | So sánh PredictedAtUtc với TransactionAtUtc của reversal; không tính cảnh báo sau sự kiện. |
| Q36 | Giao dịch nhập lớn nhưng hợp lệ có bị coi là sai không? | Không tự kết luận; cho phép người có quyền xác nhận ngoại lệ kèm lý do và lưu vết. |
| Q37 | Có giao dịch nhập nào bị ghi trùng không? | Kiểm tra IdempotencyKey, chứng từ nguồn và liên kết giao dịch; không chỉ dựa vào số lượng giống nhau. |
| Q38 | Hàng trả về có bị tính thành tiêu hao không? | RETURN là nhập lại, không phải ISSUE tiêu hao; tách rõ khi tổng hợp. |
| Q39 | Hàng NG nhập khu cách ly có được tính vào tồn khả dụng không? | Không; StockState QUARANTINE phải tách khỏi AVAILABLE. |
| Q40 | Vì sao một giao dịch bị AI đánh dấu bất thường? | Hiển thị loại giao dịch, số lượng, baseline, số mẫu, lịch sử đảo và trạng thái người duyệt. |

## Quy tắc chấp nhận chung

1. Mọi câu trả lời số liệu phải có Site, khoảng thời gian, nguồn bảng/view và thời điểm truy vấn.
2. Không có dữ liệu không đồng nghĩa với giá trị 0.
3. MOVE, SCRAP, QUARANTINE, RETURN và ISSUE là các loại nghiệp vụ khác nhau; không gộp thành một chỉ số tiêu hao.
4. Không chấm một dự báo nếu sự kiện thực tế xảy ra trước thời điểm dự báo hoặc không liên kết được đúng thực thể.
5. Câu trả lời đưa vào kho dùng chung phải được người có trách nhiệm duyệt; nội dung do model tự sinh không tự động trở thành kiến thức chuẩn.
