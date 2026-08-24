# Xếp ảnh A3 cho Windows

Bản Windows 10/11 64-bit của ứng dụng **Xếp ảnh A3 – Giữ nguyên kích thước**.

## Cài và chạy

1. Chép `XepAnhA3-Windows-x64.exe` vào máy Windows.
2. Nhấp đúp tệp EXE. Đây là bản portable tự chứa, không cần cài thêm .NET.
3. Nhập key dành riêng cho sản phẩm Xếp ảnh A3 (bắt đầu bằng `XAA3-`). Key được ghi nhớ và tự động kiểm tra ở những lần mở sau.
4. Nếu Windows SmartScreen hiện cảnh báo do tệp chưa có chữ ký thương mại, chọn **More info** → **Run anyway**.

## Chức năng

- Nhập TIFF/TIF, PNG, JPEG/JPG, BMP, GIF; HEIC hoạt động khi Windows có bộ giải mã HEIF.
- Chọn ảnh trong máy hoặc dán link chia sẻ của một thư mục Google Drive chứa nhiều ảnh (vẫn nhận link tệp riêng lẻ); phần mềm đọc các ảnh nằm trực tiếp trong thư mục, tải song song tối đa tám ảnh với phần trăm tổng rồi đưa tất cả qua cùng quy trình phân tích/xếp trang. Ảnh đã tải đủ được lưu trong bộ nhớ đệm để lần nhập sau không phải tải lại. Link cần bật **Bất kỳ ai có đường liên kết**; thư mục con và nội dung bị giới hạn quyền không được nhập.
- Tự nhận diện và tách các vật thể khỏi nền; mặt nạ riêng ngăn điểm ảnh của vật thể khác bị mang theo hoặc lặp lại.
- Giữ nguyên kích thước vật lý 100%, không tự thu nhỏ.
- Chọn khổ A3 hoặc A4 và hướng dọc/ngang; chỉ xoay vật thể 0°/180° để luôn giữ thống nhất chiều dọc/ngang.
- Tệp có hai vật thể được lồng phần trắng để thu gọn chiều ngang; tệp có bốn vật thể được xếp khít theo đường viền thật ở cả chiều ngang và chiều dọc. Biên in không chồng nhau và khoảng cách được giữ đúng theo giá trị đã nhập (mặc định 1 mm).
- Căn giữa cụm vật thể trên trang; với tệp có từ bốn vật thể, ứng dụng thử thêm lưới 2×2 để giảm số trang.
- Vật thể không thể xếp an toàn trên trang hiện tại sẽ tự chuyển sang trang tiếp theo của khổ giấy đã chọn.
- Chống nhập lặp cùng một tệp.
- Hiển thị vòng tròn phần trăm trong suốt quá trình đọc, tách vật thể và tạo bố cục để người dùng biết ứng dụng vẫn đang xử lý.
- Mỗi trang chỉ xếp các vật thể của cùng một tệp nguồn, không trộn vật thể giữa các ảnh.
- Danh sách dạng cây theo tệp nguồn; mỗi lần chỉ mở một tệp và có thể chọn/xóa cả tệp hoặc từng vật thể con.
- Bấm tên tệp để chuyển đến trang đầu của tệp; bấm vật thể con để chuyển đến đúng trang và chọn riêng vật thể đó.
- Vật thể đang chọn hiển thị hai mũi tên mờ cùng số đo chiều rộng/chiều dài theo centimet; lớp đo chỉ có trong bản xem trước và không đi vào tệp xuất.
- Bấm trực tiếp vào vật thể trong bản xem trước rồi kéo để chỉnh vị trí; tọa độ thủ công được giữ nguyên khi xuất.
- Xuất PDF/TIFF nhiều trang đúng kích thước A3 hoặc A4 và đúng DPI.
- Nút **In…** (hoặc `Ctrl+P`) mở đúng giao diện **Print Pictures** của Windows, có bản xem trước, chọn máy in, khổ giấy, chất lượng và tùy chọn **Fit picture to frame**. Phần mềm tự tạo các trang TIFF tạm trong bộ nhớ đệm và chuyển tất cả trang vào giao diện này; người dùng không cần lưu TIFF trung gian.
- Có form đăng nhập key riêng, không gọi hộp thoại mật khẩu Windows; key còn hạn đi thẳng vào ứng dụng và có phiên ngoại tuyến tối đa 72 giờ sau lần xác thực thành công.
- Mỗi key quản lý độc lập trong TH Manager; thiết bị bị gỡ sẽ bị khóa khi phần mềm kiểm tra lại (tối đa khoảng 10 giây khi có Internet).
- Góc dưới cửa sổ hiển thị đầy đủ mã thiết bị và thời hạn sử dụng.

Khi in PDF, chọn **Actual Size / 100%** và tắt **Fit to page**.

## Biên dịch lại

Cài .NET 8 SDK trên macOS, Linux hoặc Windows, sau đó chạy:

```sh
./build_windows.sh
```

Kết quả nằm tại `dist/XepAnhA3-Windows-x64.exe`.
