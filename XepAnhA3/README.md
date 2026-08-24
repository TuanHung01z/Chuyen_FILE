# Xếp ảnh A3 – Giữ nguyên kích thước

Ứng dụng macOS dùng để nhận ảnh TIFF/PNG/JPG, tự tìm các vật thể trên nền và xếp chúng lên một hoặc nhiều trang A3 hoặc A4. Kích thước vật lý luôn giữ ở 100%; ứng dụng không thu nhỏ vật thể để ép vừa trang.

Thuật toán xếp có thể xoay 0°/180°. Chiều dọc/ngang ban đầu luôn được giữ nguyên, vì vậy các mảnh dọc không bị xoay nằm ngang. Mỗi vật thể có mặt nạ điểm ảnh riêng nên phần của vật thể khác nằm trong khung cắt sẽ không bị mang theo hoặc lặp lại. Tệp có đúng hai vật thể được lồng phần trắng để thu gọn chiều ngang. Tệp có đúng bốn vật thể vẫn giữ bố cục 2×2 nhưng thử mọi cách ghép cặp và xoay 180°; các khung cắt được phép chồng lên vùng trong suốt/trắng của nhau theo đúng đường cong, cả theo chiều ngang lẫn giữa hai hàng. Bố cục được chọn theo kích thước bao thực tế để giảm khoảng trắng ở giữa và cân xa các mép giấy. Trong cả hai trường hợp, biên dạng in thật không bao giờ chồng lên nhau; nguồn nhiều hơn bốn vật thể vẫn dùng khung không giao nhau. Khoảng hở được giữ theo đúng số milimét người dùng nhập; khi nhập 0, ứng dụng vẫn chừa một điểm ảnh để hai đường cắt không chồng nhau. Logo/chữ nằm bên trong một vật thể không bị nhận lặp thành vật thể riêng.

Bấm vào một vật thể trong danh sách bên trái để chuyển ngay đến trang đang chứa vật thể đó.

Mỗi trang chỉ chứa các vật thể tách ra từ cùng một tệp nguồn. Ứng dụng không trộn vật thể của các ảnh khác nhau trên cùng một trang.

Khi một tệp có từ bốn vật thể trở lên, ứng dụng thử thêm bố cục 2×2 để tránh tốn trang. Phần không thể xếp an toàn sẽ tự chuyển sang trang tiếp theo của khổ giấy đã chọn.

## Sử dụng

1. Mở `XepAnhA3.app`.
2. Bấm **Thêm ảnh…** để chọn tệp trong máy, kéo ảnh vào vùng xem trước, hoặc bấm **Từ Google Drive…** rồi dán link chia sẻ của một thư mục ảnh hay một tệp ảnh.
3. Chọn khổ A3/A4, hướng dọc/ngang, lề và khoảng cách.
4. Kiểm tra kích thước từng vật thể theo mm và dòng trạng thái **tỷ lệ 100%**.
5. Bấm **In…** (hoặc `Command+P`) để mở bảng in macOS/driver Epson và gửi trực tiếp bố cục ở tỷ lệ 100%, không cần lưu TIFF trung gian.
6. Nếu cần lưu tệp, bấm **Xuất PDF** hoặc **Xuất TIFF**. Khi in tệp PDF đã lưu, chọn **Actual Size / 100%** và tắt **Fit to page**.

Nếu một vật thể riêng lẻ lớn hơn vùng in của khổ giấy đã chọn, ứng dụng sẽ báo lỗi thay vì tự thu nhỏ.

Link Google Drive có thể là link của một thư mục chứa nhiều ảnh hoặc link của từng tệp TIFF/PNG/JPG đã bật **Bất kỳ ai có đường liên kết**. Với link thư mục, phần mềm lấy các ảnh hỗ trợ nằm trực tiếp trong thư mục, tải song song tối đa tám ảnh với phần trăm tổng, sau đó tự chuyển sang tiến trình phân tích và xếp ảnh. Ảnh đã tải đủ được lưu trong bộ nhớ đệm để lần nhập sau không phải tải lại. Thư mục con và nội dung bị giới hạn quyền không được nhập.

## Giấy phép

- Xếp ảnh A3 chỉ chấp nhận key riêng có dạng `XAA3-XXXX-XXXX-XXXX-XXXX`; key TH Manager không dùng lẫn được.
- Sau lần kích hoạt đầu tiên, ứng dụng ghi nhớ key và tự động vào giao diện chính nếu key vẫn còn hiệu lực.
- Khi đăng nhập, ứng dụng kiểm tra trạng thái, ngày hết hạn và giới hạn thiết bị trên cùng hệ thống TH Manager Admin.
- Ứng dụng không dùng Keychain nên không bao giờ hỏi mật khẩu đăng nhập của macOS. Mã thiết bị được lưu cục bộ để quản lý số máy đã kích hoạt.
- Có thể đổi hoặc kiểm tra lại key tại menu **Xếp ảnh A3 → Quản lý giấy phép…**.
- Trong trang quản trị, dùng bộ lọc **Sản phẩm** để xem riêng TH Manager hoặc Xếp ảnh A3.
- Khi quản trị viên gỡ một thiết bị Xếp ảnh A3, ứng dụng phát hiện trong tối đa 10 giây (hoặc ngay khi được đưa lên trước), khóa giao diện và không cho máy đó tự đăng ký lại. Nút **Cho phép lại** trong danh sách thiết bị sẽ mở quyền đăng nhập lại.
- Góc dưới bên phải giao diện chính luôn hiển thị đầy đủ mã thiết bị và hạn sử dụng của key; thông tin được cập nhật sau mỗi lần kiểm tra giấy phép.

## Biên dịch lại

Trên macOS 13 trở lên có Xcode Command Line Tools:

```sh
./build_app.sh
```
