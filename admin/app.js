const SUPABASE_URL = 'https://gmwlxmlvtkksnccesurw.supabase.co';
const SUPABASE_KEY = 'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6Imdtd2x4bWx2dGtrc25jY2VzdXJ3Iiwicm9sZSI6ImFub24iLCJpYXQiOjE3NjU4NDk0NzYsImV4cCI6MjA4MTQyNTQ3Nn0.z_imCQ27xDceAm_aHr3rmhF9-G1FCn751LpySVkTGDc';

const DAY_MS = 24 * 60 * 60 * 1000;
const LIFETIME_THRESHOLD_MS = 100 * 365 * DAY_MS;
const REVOKED_DEVICE_PREFIX = 'REVOKED::';
const PRODUCTS = Object.freeze({
    'th-manager': Object.freeze({ id: 'th-manager', name: 'TH Manager', keyPrefix: '' }),
    'xep-anh-a3': Object.freeze({ id: 'xep-anh-a3', name: 'Xếp ảnh A3', keyPrefix: 'XAA3' })
});

const adminState = {
    licenses: [],
    query: '',
    product: 'all',
    filter: 'all',
    sort: 'newest',
    currentPage: 1,
    pageSize: 10,
    selectedIds: new Set(),
    activeNav: 'overview',
    editingLicenseId: null,
    detailLicenseId: null,
    deviceLicenseId: null,
    loading: true,
    loaded: false,
    error: null,
    requestSequence: 0
};

let activeModal = null;
let modalReturnFocus = null;
let toastTimer = null;
let searchTimer = null;

function escapeHtml(value) {
    return String(value ?? '').replace(/[&<>'"]/g, character => ({
        '&': '&amp;',
        '<': '&lt;',
        '>': '&gt;',
        "'": '&#39;',
        '"': '&quot;'
    })[character]);
}

function normalizeId(value) {
    return String(value ?? '');
}

function parseDate(value) {
    const date = value ? new Date(value) : null;
    return date && Number.isFinite(date.getTime()) ? date : null;
}

function isLifetimeLicense(license, now = new Date()) {
    const expiration = parseDate(license?.expires_at);
    return Boolean(expiration && expiration.getTime() - now.getTime() > LIFETIME_THRESHOLD_MS);
}

function getLicenseStatus(license, now = new Date()) {
    if (!license?.is_active) return 'revoked';
    if (isLifetimeLicense(license, now)) return 'active';

    const expiration = parseDate(license?.expires_at);
    if (!expiration || expiration.getTime() <= now.getTime()) return 'expired';
    if (expiration.getTime() - now.getTime() <= 7 * DAY_MS) return 'expiring';
    return 'active';
}

function getStatusLabel(status) {
    return {
        active: 'Hoạt động',
        expiring: 'Sắp hết hạn',
        expired: 'Hết hạn',
        revoked: 'Đã thu hồi'
    }[status] || 'Không xác định';
}

function formatDate(value, options = {}) {
    const date = parseDate(value);
    if (!date) return 'Chưa có';
    if (options.lifetime) return 'Không thời hạn';
    return new Intl.DateTimeFormat('vi-VN', {
        day: '2-digit',
        month: '2-digit',
        year: 'numeric'
    }).format(date);
}

function formatDateTime(value) {
    const date = parseDate(value);
    if (!date) return 'Chưa có';
    return new Intl.DateTimeFormat('vi-VN', {
        day: '2-digit',
        month: '2-digit',
        year: 'numeric',
        hour: '2-digit',
        minute: '2-digit'
    }).format(date);
}

function getExpiryCaption(license, now = new Date()) {
    if (isLifetimeLicense(license, now)) return 'Không thời hạn';

    const expiration = parseDate(license?.expires_at);
    if (!expiration) return 'Chưa thiết lập';

    const days = Math.ceil((expiration.getTime() - now.getTime()) / DAY_MS);
    if (days < 0) return `Quá hạn ${Math.abs(days)} ngày`;
    if (days === 0) return 'Hết hạn hôm nay';
    return `Còn ${days} ngày`;
}

function getInitials(name) {
    const words = String(name || 'Khách hàng').trim().split(/\s+/).filter(Boolean);
    return words.slice(-2).map(word => word[0]).join('').toUpperCase().slice(0, 2) || 'KH';
}

function getActivationCount(license) {
    return getActiveActivations(license).length;
}

function isRevokedActivation(activation) {
    return String(activation?.machine_id || '').startsWith(REVOKED_DEVICE_PREFIX);
}

function getActiveActivations(license) {
    const activations = Array.isArray(license?.activations) ? license.activations : [];
    return activations.filter(activation => !isRevokedActivation(activation));
}

function getOriginalMachineId(activation) {
    const machineId = String(activation?.machine_id || '');
    return isRevokedActivation(activation)
        ? machineId.slice(REVOKED_DEVICE_PREFIX.length)
        : machineId;
}

function getProductById(productId) {
    return PRODUCTS[productId] || PRODUCTS['th-manager'];
}

function getLicenseProduct(license) {
    const key = String(license?.license_key || '').trim().toUpperCase();
    return key.startsWith(`${PRODUCTS['xep-anh-a3'].keyPrefix}-`)
        ? PRODUCTS['xep-anh-a3']
        : PRODUCTS['th-manager'];
}

function matchesSearch(license, query) {
    if (!query) return true;
    const normalizedQuery = query.toLocaleLowerCase('vi-VN');
    const activations = Array.isArray(license.activations) ? license.activations : [];
    const searchable = [
        license.license_key,
        license.customer_name,
        license.id,
        getLicenseProduct(license).name,
        ...activations.flatMap(activation => [activation.machine_name, activation.machine_id])
    ].filter(Boolean).join(' ').toLocaleLowerCase('vi-VN');
    return searchable.includes(normalizedQuery);
}

function filterAndSortLicenses(licenses, options = {}) {
    const now = options.now || new Date();
    const query = String(options.query || '').trim();
    const filter = options.filter || 'all';
    const product = options.product || 'all';
    const sort = options.sort || 'newest';

    const filtered = licenses.filter(license => {
        if (!matchesSearch(license, query)) return false;
        if (product !== 'all' && getLicenseProduct(license).id !== product) return false;

        const status = getLicenseStatus(license, now);
        if (filter === 'active' && !['active', 'expiring'].includes(status)) return false;
        if (filter === 'expiring' && status !== 'expiring') return false;
        if (filter === 'expired' && status !== 'expired') return false;
        if (filter === 'revoked' && status !== 'revoked') return false;
        if (filter === 'withDevices' && getActivationCount(license) === 0) return false;
        return true;
    });

    return filtered.sort((left, right) => {
        if (sort === 'expiry') {
            const leftTime = parseDate(left.expires_at)?.getTime() ?? Number.MAX_SAFE_INTEGER;
            const rightTime = parseDate(right.expires_at)?.getTime() ?? Number.MAX_SAFE_INTEGER;
            return leftTime - rightTime;
        }
        if (sort === 'customer') {
            return String(left.customer_name || '').localeCompare(String(right.customer_name || ''), 'vi');
        }
        if (sort === 'devices') {
            return getActivationCount(right) - getActivationCount(left);
        }

        const leftTime = parseDate(left.created_at)?.getTime() ?? 0;
        const rightTime = parseDate(right.created_at)?.getTime() ?? 0;
        return rightTime - leftTime;
    });
}

function paginateRecords(records, page, pageSize) {
    const totalPages = Math.max(1, Math.ceil(records.length / pageSize));
    const safePage = Math.min(Math.max(1, page), totalPages);
    const startIndex = (safePage - 1) * pageSize;
    return {
        page: safePage,
        totalPages,
        total: records.length,
        startIndex,
        records: records.slice(startIndex, startIndex + pageSize)
    };
}

function csvEscape(value) {
    const text = String(value ?? '');
    const safeText = /^[\t ]*[=+\-@]/.test(text) ? `'${text}` : text;
    return /[",\r\n]/.test(safeText) ? `"${safeText.replace(/"/g, '""')}"` : safeText;
}

function buildCsv(records, now = new Date()) {
    const headers = [
        'Mã giấy phép',
        'Khách hàng',
        'Sản phẩm',
        'Trạng thái',
        'Thiết bị đang dùng',
        'Giới hạn thiết bị',
        'Ngày hết hạn',
        'Ngày tạo',
        'Tên thiết bị'
    ];

    const rows = records.map(license => {
        const activations = getActiveActivations(license);
        return [
            license.license_key,
            license.customer_name,
            getLicenseProduct(license).name,
            getStatusLabel(getLicenseStatus(license, now)),
            activations.length,
            Number(license.max_machines) || 1,
            isLifetimeLicense(license, now) ? 'Không thời hạn' : formatDate(license.expires_at),
            formatDate(license.created_at),
            activations.map(activation => activation.machine_name || activation.machine_id || '').join('; ')
        ].map(csvEscape).join(',');
    });

    return `\uFEFF${headers.map(csvEscape).join(',')}\r\n${rows.join('\r\n')}`;
}

function generateKey(productId = 'th-manager') {
    const product = getProductById(productId);
    const characters = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    const bytes = new Uint32Array(16);

    if (globalThis.crypto?.getRandomValues) {
        globalThis.crypto.getRandomValues(bytes);
    } else {
        for (let index = 0; index < bytes.length; index += 1) {
            bytes[index] = Math.floor(Math.random() * 0xffffffff);
        }
    }

    const body = Array.from(bytes, byte => characters[byte % characters.length]).join('');
    const groups = body.match(/.{1,4}/g).join('-');
    return product.keyPrefix ? `${product.keyPrefix}-${groups}` : groups;
}

function getUniqueKey(productId = 'th-manager') {
    const existingKeys = new Set(adminState.licenses.map(license => license.license_key));
    for (let attempt = 0; attempt < 20; attempt += 1) {
        const key = generateKey(productId);
        if (!existingKeys.has(key)) return key;
    }
    throw new Error('Không thể tạo mã giấy phép duy nhất');
}

async function apiRequest(resource, options = {}) {
    const headers = {
        apikey: SUPABASE_KEY,
        Authorization: `Bearer ${SUPABASE_KEY}`,
        ...options.headers
    };

    const response = await fetch(`${SUPABASE_URL}/rest/v1/${resource}`, {
        ...options,
        headers
    });

    const responseText = response.status === 204 ? '' : await response.text();

    if (!response.ok) {
        let detail = responseText;
        try {
            const payload = JSON.parse(responseText);
            detail = payload.message || payload.details || payload.hint || responseText;
        } catch (error) {
            // Phản hồi không phải JSON: giữ nguyên nội dung để hỗ trợ chẩn đoán.
        }

        const requestError = new Error(detail || `Yêu cầu không thành công (${response.status})`);
        requestError.status = response.status;
        throw requestError;
    }

    return responseText ? JSON.parse(responseText) : null;
}

function setConnectionState(state, text) {
    const status = document.getElementById('systemStatus');
    status.dataset.state = state;
    document.getElementById('connectionStatus').textContent = text;
}

function showToast(message, tone = 'success', title = null) {
    const toast = document.getElementById('toast');
    const defaultTitles = {
        success: 'Đã hoàn tất',
        warning: 'Cần chú ý',
        error: 'Không thể thực hiện',
        info: 'Thông báo'
    };

    clearTimeout(toastTimer);
    toast.dataset.tone = tone;
    toast.setAttribute('role', tone === 'error' ? 'alert' : 'status');
    document.getElementById('toastTitle').textContent = title || defaultTitles[tone] || defaultTitles.info;
    document.getElementById('toastMessage').textContent = message;
    toast.hidden = false;
    requestAnimationFrame(() => toast.classList.add('show'));

    toastTimer = setTimeout(() => {
        toast.classList.remove('show');
        setTimeout(() => {
            if (!toast.classList.contains('show')) toast.hidden = true;
        }, 160);
    }, 3400);
}

function getLicenseById(id) {
    const normalizedId = normalizeId(id);
    return adminState.licenses.find(license => normalizeId(license.id) === normalizedId) || null;
}

function pruneSelection() {
    const availableIds = new Set(adminState.licenses.map(license => normalizeId(license.id)));
    adminState.selectedIds.forEach(id => {
        if (!availableIds.has(id)) adminState.selectedIds.delete(id);
    });
}

async function fetchLicenses(options = {}) {
    const requestId = ++adminState.requestSequence;
    adminState.loading = true;
    adminState.error = null;
    setConnectionState('loading', 'Đang đồng bộ');
    setRefreshButtonState(true);
    renderDashboard();

    try {
        const result = await apiRequest('licenses?select=*,activations(*)&order=created_at.desc');
        if (requestId !== adminState.requestSequence) return;
        if (!Array.isArray(result)) throw new Error('Dữ liệu giấy phép không đúng định dạng');

        adminState.licenses = result.map(license => ({
            ...license,
            activations: Array.isArray(license.activations) ? license.activations : []
        }));
        adminState.loaded = true;
        adminState.error = null;
        pruneSelection();
        setConnectionState('online', 'Đã kết nối');
        document.getElementById('lastUpdated').textContent = new Intl.DateTimeFormat('vi-VN', {
            hour: '2-digit',
            minute: '2-digit',
            day: '2-digit',
            month: '2-digit'
        }).format(new Date());
    } catch (error) {
        if (requestId !== adminState.requestSequence) return;
        console.error('[Admin] Không thể tải giấy phép:', error);
        adminState.error = error;
        setConnectionState('error', 'Mất kết nối');
        if (adminState.loaded && !options.quiet) {
            showToast('Không thể cập nhật dữ liệu mới. Dữ liệu gần nhất vẫn đang được hiển thị.', 'error');
        }
    } finally {
        if (requestId === adminState.requestSequence) {
            adminState.loading = false;
            setRefreshButtonState(false);
            renderDashboard();
        }
    }
}

function setRefreshButtonState(loading) {
    const button = document.getElementById('refreshButton');
    button.disabled = loading;
    button.textContent = loading ? 'Đang làm mới…' : 'Làm mới';
}

function getSummary(now = new Date()) {
    const statuses = adminState.licenses.map(license => getLicenseStatus(license, now));
    const devices = adminState.licenses.reduce((sum, license) => sum + getActivationCount(license), 0);
    const capacity = adminState.licenses.reduce((sum, license) => sum + (Number(license.max_machines) || 1), 0);
    const customers = new Set(adminState.licenses.map(license => String(license.customer_name || '').trim()).filter(Boolean));

    return {
        total: adminState.licenses.length,
        active: statuses.filter(status => ['active', 'expiring'].includes(status)).length,
        expiring: statuses.filter(status => status === 'expiring').length,
        expired: statuses.filter(status => status === 'expired').length,
        revoked: statuses.filter(status => status === 'revoked').length,
        devices,
        capacity,
        customers: customers.size
    };
}

function renderSummary() {
    const summary = getSummary();
    const showPlaceholder = adminState.loading && !adminState.loaded;

    document.getElementById('totalLicenses').textContent = showPlaceholder ? '—' : summary.total;
    document.getElementById('activeLicenses').textContent = showPlaceholder ? '—' : summary.active;
    document.getElementById('expiringSoon').textContent = showPlaceholder ? '—' : summary.expiring;
    document.getElementById('activeDevices').textContent = showPlaceholder ? '—' : summary.devices;

    document.getElementById('customerCountLabel').textContent = showPlaceholder
        ? 'Đang tổng hợp khách hàng'
        : `${summary.customers} khách hàng đã được cấp phép`;
    document.getElementById('expiredCountLabel').textContent = showPlaceholder
        ? 'Đang kiểm tra trạng thái'
        : `${summary.expired} hết hạn • ${summary.revoked} đã thu hồi`;
    document.getElementById('expiringDays').textContent = 'Trong 7 ngày tới';
    document.getElementById('deviceCapacityLabel').textContent = showPlaceholder
        ? 'Đang tổng hợp thiết bị'
        : `${summary.devices}/${summary.capacity} vị trí thiết bị đang sử dụng`;

    document.getElementById('navTotalCount').textContent = summary.total;
    document.getElementById('navActiveCount').textContent = summary.active;
    document.getElementById('navExpiringCount').textContent = summary.expiring;
    document.getElementById('navDeviceCount').textContent = summary.devices;
}

function getVisibleResult() {
    const filtered = filterAndSortLicenses(adminState.licenses, {
        query: adminState.query,
        product: adminState.product,
        filter: adminState.filter,
        sort: adminState.sort
    });
    const paginated = paginateRecords(filtered, adminState.currentPage, adminState.pageSize);
    adminState.currentPage = paginated.page;
    return { filtered, paginated };
}

function renderStatusBadge(status) {
    return `<span class="status-badge" data-status="${status}">${getStatusLabel(status)}</span>`;
}

function renderTableState(type) {
    const tbody = document.getElementById('licenseList');
    const states = {
        loading: `
            <tr class="state-row"><td colspan="8">
                <div class="table-state"><div class="loading-line"></div><strong>Đang tải dữ liệu</strong><p>Vui lòng chờ trong giây lát.</p></div>
            </td></tr>`,
        error: `
            <tr class="state-row"><td colspan="8">
                <div class="table-state"><strong>Không thể tải dữ liệu</strong><p>Kiểm tra kết nối và thử lại.</p><button class="button button-secondary retry-button" type="button">Thử lại</button></div>
            </td></tr>`,
        empty: `
            <tr class="state-row"><td colspan="8">
                <div class="table-state"><strong>Chưa có giấy phép</strong><p>Tạo giấy phép đầu tiên để bắt đầu quản lý thiết bị.</p><button class="button button-primary empty-create-button" type="button">Tạo giấy phép</button></div>
            </td></tr>`,
        noResults: `
            <tr class="state-row"><td colspan="8">
                <div class="table-state"><strong>Không tìm thấy giấy phép phù hợp</strong><p>Thử từ khóa khác hoặc xóa bộ lọc hiện tại.</p><button class="button button-secondary clear-filter-button" type="button">Xóa bộ lọc</button></div>
            </td></tr>`
    };
    tbody.innerHTML = states[type];
}

function renderLicenseTable() {
    const tbody = document.getElementById('licenseList');
    const { filtered, paginated } = getVisibleResult();
    const now = new Date();

    const summaryText = adminState.filter === 'withDevices'
        ? `${filtered.length} giấy phép có thiết bị trong ${adminState.licenses.length} bản ghi`
        : `${filtered.length} giấy phép phù hợp trong ${adminState.licenses.length} bản ghi`;
    document.getElementById('licenseListCount').textContent = adminState.loaded
        ? summaryText
        : 'Đang tải dữ liệu giấy phép';

    if (adminState.loading && !adminState.loaded) {
        renderTableState('loading');
        renderPagination(paginated);
        updateSelectionBar(paginated.records);
        return;
    }
    if (adminState.error && !adminState.loaded) {
        renderTableState('error');
        renderPagination(paginated);
        updateSelectionBar(paginated.records);
        return;
    }
    if (adminState.licenses.length === 0) {
        renderTableState('empty');
        renderPagination(paginated);
        updateSelectionBar(paginated.records);
        return;
    }
    if (filtered.length === 0) {
        renderTableState('noResults');
        renderPagination(paginated);
        updateSelectionBar(paginated.records);
        return;
    }

    tbody.innerHTML = paginated.records.map(license => {
        const id = normalizeId(license.id);
        const key = String(license.license_key || 'Chưa có mã');
        const customer = String(license.customer_name || 'Chưa có tên');
        const activations = getActiveActivations(license);
        const maxMachines = Math.max(1, Number(license.max_machines) || 1);
        const devicePercent = Math.min(100, Math.round((activations.length / maxMachines) * 100));
        const deviceNames = activations.map(activation => activation.machine_name || activation.machine_id || 'Thiết bị chưa đặt tên').join(', ');
        const status = getLicenseStatus(license, now);
        const product = getLicenseProduct(license);
        const selected = adminState.selectedIds.has(id);

        return `
            <tr data-license-id="${escapeHtml(id)}" class="${selected ? 'selected' : ''}">
                <td><input class="checkbox row-checkbox" type="checkbox" data-id="${escapeHtml(id)}" aria-label="Chọn giấy phép ${escapeHtml(key)}" ${selected ? 'checked' : ''}></td>
                <td>
                    <div class="license-key-row">
                        <span class="license-key" title="${escapeHtml(key)}">${escapeHtml(key)}</span>
                        <button class="copy-license-btn" type="button" data-id="${escapeHtml(id)}" aria-label="Sao chép mã giấy phép">Sao chép</button>
                    </div>
                    <span class="cell-meta">${escapeHtml(product.name)} • ID ${escapeHtml(id.slice(-8) || id)}</span>
                </td>
                <td>
                    <div class="customer-cell">
                        <span class="customer-avatar" aria-hidden="true">${escapeHtml(getInitials(customer))}</span>
                        <span class="customer-name" title="${escapeHtml(customer)}">${escapeHtml(customer)}</span>
                    </div>
                </td>
                <td>
                    <button class="device-link" type="button" data-id="${escapeHtml(id)}" title="${escapeHtml(deviceNames || 'Chưa có thiết bị')}">
                        <span>${activations.length}/${maxMachines}</span>
                        <span class="mini-meter" aria-hidden="true"><span style="width:${devicePercent}%"></span></span>
                    </button>
                </td>
                <td>
                    <span class="date-primary">${escapeHtml(formatDate(license.expires_at, { lifetime: isLifetimeLicense(license, now) }))}</span>
                    <span class="cell-secondary">${escapeHtml(getExpiryCaption(license, now))}</span>
                </td>
                <td>
                    <span class="date-primary">${escapeHtml(formatDate(license.created_at))}</span>
                    <span class="cell-secondary">${license.created_at ? escapeHtml(formatDateTime(license.created_at)) : 'Không có thời gian'}</span>
                </td>
                <td>${renderStatusBadge(status)}</td>
                <td><button class="detail-link" type="button" data-id="${escapeHtml(id)}">Chi tiết</button></td>
            </tr>`;
    }).join('');

    renderPagination(paginated);
    updateSelectionBar(paginated.records);
}

function getPaginationItems(currentPage, totalPages) {
    if (totalPages <= 5) return Array.from({ length: totalPages }, (_, index) => index + 1);

    const pages = new Set([1, totalPages, currentPage - 1, currentPage, currentPage + 1]);
    const sorted = [...pages].filter(page => page >= 1 && page <= totalPages).sort((left, right) => left - right);
    const result = [];
    sorted.forEach((page, index) => {
        if (index > 0 && page - sorted[index - 1] > 1) result.push('ellipsis');
        result.push(page);
    });
    return result;
}

function renderPagination(paginated) {
    const start = paginated.total === 0 ? 0 : paginated.startIndex + 1;
    const end = Math.min(paginated.startIndex + paginated.records.length, paginated.total);
    document.getElementById('showingStart').textContent = start;
    document.getElementById('showingEnd').textContent = end;
    document.getElementById('totalCount').textContent = paginated.total;

    const pagination = document.getElementById('pagination');
    const pageItems = getPaginationItems(paginated.page, paginated.totalPages);
    pagination.innerHTML = `
        <button class="page-button" type="button" data-page="${paginated.page - 1}" ${paginated.page <= 1 ? 'disabled' : ''} aria-label="Trang trước">Trước</button>
        ${pageItems.map(item => item === 'ellipsis'
            ? '<span class="page-ellipsis" aria-hidden="true">…</span>'
            : `<button class="page-button ${item === paginated.page ? 'active' : ''}" type="button" data-page="${item}" ${item === paginated.page ? 'aria-current="page"' : ''}>${item}</button>`
        ).join('')}
        <button class="page-button" type="button" data-page="${paginated.page + 1}" ${paginated.page >= paginated.totalPages ? 'disabled' : ''} aria-label="Trang sau">Sau</button>`;
}

function renderNavigation() {
    document.querySelectorAll('.nav-item').forEach(button => {
        button.classList.toggle('active', button.dataset.nav === adminState.activeNav);
    });
    document.querySelectorAll('.filter-tab').forEach(button => {
        const active = button.dataset.filter === adminState.filter;
        button.classList.toggle('active', active);
        button.setAttribute('aria-pressed', String(active));
    });
}

function updateSelectionBar(pageRecords = getVisibleResult().paginated.records) {
    const selectionBar = document.getElementById('selectionBar');
    document.getElementById('selectedCount').textContent = adminState.selectedIds.size;
    selectionBar.hidden = adminState.selectedIds.size === 0;
    document.getElementById('bulkEditButton').disabled = adminState.selectedIds.size !== 1;
    document.getElementById('bulkRevokeButton').disabled = adminState.selectedIds.size === 0;
    document.getElementById('bulkDeleteButton').disabled = adminState.selectedIds.size === 0;

    const pageIds = pageRecords.map(license => normalizeId(license.id));
    const selectedOnPage = pageIds.filter(id => adminState.selectedIds.has(id)).length;
    const selectAll = document.getElementById('selectAll');
    selectAll.checked = pageIds.length > 0 && selectedOnPage === pageIds.length;
    selectAll.indeterminate = selectedOnPage > 0 && selectedOnPage < pageIds.length;
    selectAll.disabled = pageIds.length === 0;
}

function renderDashboard() {
    renderSummary();
    renderNavigation();
    renderLicenseTable();
}

function setFilter(filter, options = {}) {
    adminState.filter = filter;
    adminState.currentPage = 1;
    if (!options.keepNav) adminState.activeNav = filter === 'withDevices' ? 'devices' : 'licenses';
    renderDashboard();
}

function clearFilters() {
    adminState.query = '';
    adminState.product = 'all';
    adminState.filter = 'all';
    adminState.sort = 'newest';
    adminState.currentPage = 1;
    adminState.activeNav = 'licenses';
    document.getElementById('searchInput').value = '';
    document.getElementById('productFilter').value = 'all';
    document.getElementById('sortSelect').value = 'newest';
    renderDashboard();
}

function setPage(page) {
    if (!Number.isFinite(page)) return;
    adminState.currentPage = page;
    renderLicenseTable();
    document.getElementById('licenseSection').scrollIntoView({ behavior: 'smooth', block: 'start' });
}

function toggleSelection(id, checked) {
    const normalizedId = normalizeId(id);
    if (checked) adminState.selectedIds.add(normalizedId);
    else adminState.selectedIds.delete(normalizedId);
    renderLicenseTable();
}

function toggleSelectAll(checked) {
    const pageRecords = getVisibleResult().paginated.records;
    pageRecords.forEach(license => {
        const id = normalizeId(license.id);
        if (checked) adminState.selectedIds.add(id);
        else adminState.selectedIds.delete(id);
    });
    renderLicenseTable();
}

function clearSelection() {
    adminState.selectedIds.clear();
    renderLicenseTable();
}

async function copyText(value) {
    const text = String(value || '');
    try {
        if (navigator.clipboard?.writeText && window.isSecureContext) {
            await navigator.clipboard.writeText(text);
        } else {
            const textarea = document.createElement('textarea');
            textarea.value = text;
            textarea.setAttribute('readonly', '');
            textarea.style.position = 'fixed';
            textarea.style.opacity = '0';
            document.body.appendChild(textarea);
            textarea.select();
            const copied = document.execCommand('copy');
            textarea.remove();
            if (!copied) throw new Error('Trình duyệt từ chối sao chép');
        }
        showToast('Đã sao chép mã giấy phép.', 'success');
        return true;
    } catch (error) {
        console.error('[Admin] Không thể sao chép:', error);
        showToast('Không thể sao chép tự động. Vui lòng thử lại.', 'error');
        return false;
    }
}

function exportCsv() {
    const records = filterAndSortLicenses(adminState.licenses, {
        query: adminState.query,
        product: adminState.product,
        filter: adminState.filter,
        sort: adminState.sort
    });

    if (records.length === 0) {
        showToast('Không có dữ liệu phù hợp để xuất.', 'warning');
        return;
    }

    const blob = new Blob([buildCsv(records)], { type: 'text/csv;charset=utf-8' });
    const url = URL.createObjectURL(blob);
    const link = document.createElement('a');
    link.href = url;
    link.download = `th-manager-giay-phep-${new Date().toISOString().slice(0, 10)}.csv`;
    document.body.appendChild(link);
    link.click();
    link.remove();
    setTimeout(() => URL.revokeObjectURL(url), 0);
    showToast(`Đã xuất ${records.length} giấy phép ra CSV.`, 'success');
}

function openModal(modalId, focusTarget = null) {
    if (activeModal && activeModal.id !== modalId) closeModal(activeModal.id, { restoreFocus: false, immediate: true });

    const modal = document.getElementById(modalId);
    if (!modal) return;
    modalReturnFocus = document.activeElement;
    activeModal = modal;
    modal.hidden = false;
    document.body.classList.add('modal-open');
    requestAnimationFrame(() => {
        modal.classList.add('show');
        const target = focusTarget || modal.querySelector('[autofocus], input:not([disabled]), select:not([disabled]), button:not([disabled])');
        target?.focus();
    });
}

function closeModal(modalId, options = {}) {
    const modal = document.getElementById(modalId);
    if (!modal || modal.hidden) return;
    modal.classList.remove('show');

    const finish = () => {
        modal.hidden = true;
        if (activeModal === modal) activeModal = null;
        if (!activeModal) document.body.classList.remove('modal-open');
        if (options.restoreFocus !== false) modalReturnFocus?.focus?.();
        modalReturnFocus = null;
    };

    if (options.immediate) finish();
    else setTimeout(finish, 150);
}

function trapModalFocus(event) {
    if (!activeModal || event.key !== 'Tab') return;
    const focusable = [...activeModal.querySelectorAll(
        'button:not([disabled]), input:not([disabled]), select:not([disabled]), textarea:not([disabled]), [tabindex]:not([tabindex="-1"])'
    )].filter(element => !element.hidden && element.offsetParent !== null);
    if (focusable.length === 0) return;

    const first = focusable[0];
    const last = focusable[focusable.length - 1];
    if (event.shiftKey && document.activeElement === first) {
        event.preventDefault();
        last.focus();
    } else if (!event.shiftKey && document.activeElement === last) {
        event.preventDefault();
        first.focus();
    }
}

function setButtonBusy(button, busy, busyText, idleText) {
    button.disabled = busy;
    button.textContent = busy ? busyText : idleText;
}

function openCreateModal() {
    document.getElementById('createLicenseForm').reset();
    document.getElementById('productSelect').value = 'xep-anh-a3';
    document.getElementById('duration').value = '30d';
    document.getElementById('maxMachines').value = '1';
    openModal('createModal', document.getElementById('customerName'));
}

function getExpirationFromDuration(duration) {
    if (duration === 'lifetime') return '9999-12-30T23:59:59.000Z';
    const amount = Number.parseInt(duration, 10);
    if (!Number.isFinite(amount) || amount <= 0) throw new Error('Thời hạn giấy phép không hợp lệ');
    const unit = duration.endsWith('h') ? 60 * 60 * 1000 : DAY_MS;
    return new Date(Date.now() + amount * unit).toISOString();
}

async function createLicense(event) {
    event?.preventDefault();
    const form = document.getElementById('createLicenseForm');
    if (!form.reportValidity()) return;

    const customerName = document.getElementById('customerName').value.trim();
    if (!customerName) {
        document.getElementById('customerName').focus();
        showToast('Vui lòng nhập tên khách hàng.', 'warning');
        return;
    }

    const button = document.getElementById('createSubmitButton');
    setButtonBusy(button, true, 'Đang tạo…', 'Tạo giấy phép');

    try {
        const productId = document.getElementById('productSelect').value;
        const product = getProductById(productId);
        let createdKey = '';
        let lastError = null;
        for (let attempt = 0; attempt < 3; attempt += 1) {
            createdKey = getUniqueKey(productId);
            const payload = {
                license_key: createdKey,
                customer_name: customerName,
                expires_at: getExpirationFromDuration(document.getElementById('duration').value),
                max_machines: Number.parseInt(document.getElementById('maxMachines').value, 10),
                is_active: true
            };

            try {
                await apiRequest('licenses', {
                    method: 'POST',
                    headers: {
                        'Content-Type': 'application/json',
                        Prefer: 'return=representation'
                    },
                    body: JSON.stringify(payload)
                });
                lastError = null;
                break;
            } catch (error) {
                lastError = error;
                if (error.status !== 409) throw error;
            }
        }
        if (lastError) throw lastError;

        closeModal('createModal');
        form.reset();
        await fetchLicenses({ quiet: true });
        showToast(`Đã tạo key ${product.name}: ${createdKey}.`, 'success');
    } catch (error) {
        console.error('[Admin] Không thể tạo giấy phép:', error);
        showToast('Không thể tạo giấy phép. Dữ liệu đã nhập vẫn được giữ lại.', 'error');
    } finally {
        setButtonBusy(button, false, 'Đang tạo…', 'Tạo giấy phép');
    }
}

function editSelectedLicense() {
    if (adminState.selectedIds.size !== 1) {
        showToast('Chỉ chọn một giấy phép để chỉnh sửa.', 'warning');
        return;
    }
    openEditModal([...adminState.selectedIds][0]);
}

function openEditModal(id) {
    const license = getLicenseById(id);
    if (!license) return;

    adminState.editingLicenseId = normalizeId(license.id);
    document.getElementById('editCustomerName').value = license.customer_name || '';
    const expiration = parseDate(license.expires_at);
    document.getElementById('editExpiresAt').value = expiration ? expiration.toISOString().slice(0, 10) : '';
    document.getElementById('editMaxMachines').value = String(license.max_machines || 1);
    document.getElementById('editIsActive').checked = Boolean(license.is_active);
    openModal('editModal', document.getElementById('editCustomerName'));
}

async function saveEditLicense(event) {
    event?.preventDefault();
    if (!adminState.editingLicenseId) return;

    const form = document.getElementById('editLicenseForm');
    if (!form.reportValidity()) return;

    const license = getLicenseById(adminState.editingLicenseId);
    if (!license) return;
    const maxMachines = Number.parseInt(document.getElementById('editMaxMachines').value, 10);
    if (maxMachines < getActivationCount(license)) {
        showToast(`Giới hạn không thể thấp hơn ${getActivationCount(license)} thiết bị đang sử dụng.`, 'warning');
        return;
    }

    const dateValue = document.getElementById('editExpiresAt').value;
    const expiration = new Date(`${dateValue}T23:59:59`);
    if (!dateValue || !Number.isFinite(expiration.getTime())) {
        showToast('Ngày hết hạn không hợp lệ.', 'warning');
        return;
    }

    const payload = {
        customer_name: document.getElementById('editCustomerName').value.trim(),
        expires_at: expiration.toISOString(),
        max_machines: maxMachines,
        is_active: document.getElementById('editIsActive').checked
    };
    const button = document.getElementById('editSubmitButton');
    setButtonBusy(button, true, 'Đang lưu…', 'Lưu thay đổi');

    try {
        await apiRequest(`licenses?id=eq.${encodeURIComponent(adminState.editingLicenseId)}`, {
            method: 'PATCH',
            headers: {
                'Content-Type': 'application/json',
                Prefer: 'return=minimal'
            },
            body: JSON.stringify(payload)
        });
        closeModal('editModal');
        adminState.editingLicenseId = null;
        adminState.selectedIds.clear();
        await fetchLicenses({ quiet: true });
        showToast('Đã cập nhật giấy phép.', 'success');
    } catch (error) {
        console.error('[Admin] Không thể cập nhật giấy phép:', error);
        showToast('Không thể lưu thay đổi. Vui lòng thử lại.', 'error');
    } finally {
        setButtonBusy(button, false, 'Đang lưu…', 'Lưu thay đổi');
    }
}

function openLicenseDetails(id) {
    const license = getLicenseById(id);
    if (!license) return;
    adminState.detailLicenseId = normalizeId(license.id);
    renderLicenseDetails(license);
    openModal('detailsModal');
}

function renderLicenseDetails(license) {
    const now = new Date();
    const status = getLicenseStatus(license, now);
    const activations = getActiveActivations(license);
    const product = getLicenseProduct(license);
    const body = document.getElementById('detailsModalBody');

    body.innerHTML = `
        <div class="detail-key-panel">
            <div><span>Mã giấy phép</span><code>${escapeHtml(license.license_key || 'Chưa có mã')}</code></div>
            ${renderStatusBadge(status)}
        </div>
        <dl class="detail-grid">
            <div class="detail-item"><dt>Khách hàng</dt><dd>${escapeHtml(license.customer_name || 'Chưa có tên')}</dd></div>
            <div class="detail-item"><dt>Sản phẩm</dt><dd>${escapeHtml(product.name)}</dd></div>
            <div class="detail-item"><dt>Thiết bị</dt><dd>${activations.length}/${Number(license.max_machines) || 1} thiết bị</dd></div>
            <div class="detail-item"><dt>Thời hạn</dt><dd>${escapeHtml(formatDate(license.expires_at, { lifetime: isLifetimeLicense(license, now) }))}</dd></div>
            <div class="detail-item"><dt>Ngày tạo</dt><dd>${escapeHtml(formatDateTime(license.created_at))}</dd></div>
            <div class="detail-item"><dt>Mã bản ghi</dt><dd>${escapeHtml(normalizeId(license.id))}</dd></div>
        </dl>`;

    document.getElementById('detailsToggleButton').textContent = license.is_active ? 'Thu hồi' : 'Kích hoạt lại';
    document.getElementById('detailsToggleButton').className = license.is_active
        ? 'button button-danger-quiet'
        : 'button button-secondary';
}

async function toggleLicense(id, nextActiveState = null) {
    const license = getLicenseById(id);
    if (!license) return;
    const nextState = nextActiveState ?? !license.is_active;
    const action = nextState ? 'kích hoạt lại' : 'thu hồi';
    if (!window.confirm(`Bạn có chắc muốn ${action} giấy phép ${license.license_key}?`)) return;

    try {
        await apiRequest(`licenses?id=eq.${encodeURIComponent(normalizeId(id))}`, {
            method: 'PATCH',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ is_active: nextState })
        });
        closeModal('detailsModal');
        await fetchLicenses({ quiet: true });
        showToast(nextState ? 'Đã kích hoạt lại giấy phép.' : 'Đã thu hồi giấy phép.', 'success');
    } catch (error) {
        console.error('[Admin] Không thể đổi trạng thái giấy phép:', error);
        showToast('Không thể cập nhật trạng thái giấy phép.', 'error');
    }
}

async function revokeSelectedLicenses() {
    const ids = [...adminState.selectedIds];
    if (ids.length === 0) return;
    if (!window.confirm(`Thu hồi ${ids.length} giấy phép đã chọn?`)) return;

    const button = document.getElementById('bulkRevokeButton');
    setButtonBusy(button, true, 'Đang thu hồi…', 'Thu hồi');
    try {
        await Promise.all(ids.map(id => apiRequest(`licenses?id=eq.${encodeURIComponent(id)}`, {
            method: 'PATCH',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ is_active: false })
        })));
        adminState.selectedIds.clear();
        await fetchLicenses({ quiet: true });
        showToast(`Đã thu hồi ${ids.length} giấy phép.`, 'success');
    } catch (error) {
        console.error('[Admin] Không thể thu hồi giấy phép:', error);
        showToast('Một số giấy phép chưa thể thu hồi. Vui lòng kiểm tra lại.', 'error');
    } finally {
        setButtonBusy(button, false, 'Đang thu hồi…', 'Thu hồi');
    }
}

async function deleteSelectedLicenses() {
    const ids = [...adminState.selectedIds];
    if (ids.length === 0) return;
    if (!window.confirm(`Xóa vĩnh viễn ${ids.length} giấy phép và toàn bộ thiết bị liên quan? Hành động này không thể hoàn tác.`)) return;

    const button = document.getElementById('bulkDeleteButton');
    setButtonBusy(button, true, 'Đang xóa…', 'Xóa');
    try {
        for (const id of ids) {
            await apiRequest(`activations?license_id=eq.${encodeURIComponent(id)}`, { method: 'DELETE' });
            await apiRequest(`licenses?id=eq.${encodeURIComponent(id)}`, { method: 'DELETE' });
        }
        adminState.selectedIds.clear();
        await fetchLicenses({ quiet: true });
        showToast(`Đã xóa ${ids.length} giấy phép.`, 'success');
    } catch (error) {
        console.error('[Admin] Không thể xóa giấy phép:', error);
        showToast('Không thể hoàn tất thao tác xóa. Dữ liệu đã được làm mới để bạn kiểm tra.', 'error');
        await fetchLicenses({ quiet: true });
    } finally {
        setButtonBusy(button, false, 'Đang xóa…', 'Xóa');
    }
}

function showDevicesModal(id) {
    const license = getLicenseById(id);
    if (!license) return;
    adminState.deviceLicenseId = normalizeId(license.id);
    renderDevicesModal(license);
    openModal('devicesModal');
}

function renderDevicesModal(license) {
    const allActivations = Array.isArray(license.activations) ? license.activations : [];
    const activations = getActiveActivations(license);
    const revokedActivations = allActivations.filter(isRevokedActivation);
    const maxMachines = Math.max(1, Number(license.max_machines) || 1);
    const percent = Math.min(100, Math.round((activations.length / maxMachines) * 100));
    const body = document.getElementById('devicesModalBody');

    const summary = `
        <div class="device-summary">
            <div>
                <strong>${activations.length}/${maxMachines} thiết bị đang sử dụng</strong>
                <span>${escapeHtml(license.customer_name || 'Chưa có khách hàng')} • ${escapeHtml(license.license_key || '')}${revokedActivations.length ? ` • ${revokedActivations.length} đã gỡ` : ''}</span>
            </div>
            <div class="usage-meter" aria-label="Đã dùng ${percent}% giới hạn thiết bị"><span style="width:${percent}%"></span></div>
        </div>`;

    if (allActivations.length === 0) {
        body.innerHTML = `${summary}<div class="modal-empty"><strong>Chưa có thiết bị nào được kích hoạt</strong><p>Thiết bị sẽ xuất hiện tại đây sau lần đăng nhập đầu tiên.</p></div>`;
        return;
    }

    body.innerHTML = `${summary}
        <div class="device-table-wrap">
            <table class="device-table">
                <thead><tr><th>STT</th><th>Tên thiết bị</th><th>Mã thiết bị</th><th>Kích hoạt lúc</th><th>Thao tác</th></tr></thead>
                <tbody>
                    ${allActivations.map((activation, index) => {
                        const revoked = isRevokedActivation(activation);
                        return `
                        <tr class="${revoked ? 'revoked-device-row' : ''}">
                            <td>${index + 1}</td>
                            <td><span class="device-name">${escapeHtml(activation.machine_name || 'Thiết bị chưa đặt tên')}</span>${revoked ? '<span class="cell-secondary">Đã gỡ và đang bị chặn</span>' : ''}</td>
                            <td><span class="device-id" title="${escapeHtml(getOriginalMachineId(activation) || 'N/A')}">${escapeHtml(getOriginalMachineId(activation) || 'N/A')}</span></td>
                            <td>${escapeHtml(formatDateTime(activation.activated_at))}</td>
                            <td>${revoked
                                ? `<button class="restore-device-button" type="button" data-activation-id="${escapeHtml(normalizeId(activation.id))}">Cho phép lại</button>`
                                : `<button class="remove-device-button" type="button" data-activation-id="${escapeHtml(normalizeId(activation.id))}">Gỡ thiết bị</button>`}
                            </td>
                        </tr>`;
                    }).join('')}
                </tbody>
            </table>
        </div>`;
}

async function removeDevice(activationId) {
    const license = getLicenseById(adminState.deviceLicenseId);
    if (!license) return;
    const activation = (license.activations || []).find(item => normalizeId(item.id) === normalizeId(activationId));
    const deviceName = activation?.machine_name || activation?.machine_id || 'thiết bị này';
    if (!window.confirm(`Gỡ “${deviceName}” khỏi giấy phép ${license.license_key}?`)) return;

    const button = document.querySelector(`.remove-device-button[data-activation-id="${CSS.escape(normalizeId(activationId))}"]`);
    if (button) setButtonBusy(button, true, 'Đang gỡ…', 'Gỡ thiết bị');

    try {
        const isXepAnhA3 = getLicenseProduct(license).id === 'xep-anh-a3';
        if (isXepAnhA3) {
            await apiRequest(`activations?id=eq.${encodeURIComponent(normalizeId(activationId))}`, {
                method: 'PATCH',
                headers: {
                    'Content-Type': 'application/json',
                    Prefer: 'return=representation'
                },
                body: JSON.stringify({
                    machine_id: REVOKED_DEVICE_PREFIX + getOriginalMachineId(activation)
                })
            });
        } else {
            await apiRequest(`activations?id=eq.${encodeURIComponent(normalizeId(activationId))}`, { method: 'DELETE' });
        }
        await fetchLicenses({ quiet: true });
        const updatedLicense = getLicenseById(adminState.deviceLicenseId);
        if (updatedLicense) renderDevicesModal(updatedLicense);
        showToast('Đã gỡ thiết bị khỏi giấy phép.', 'success');
    } catch (error) {
        console.error('[Admin] Không thể gỡ thiết bị:', error);
        showToast('Không thể gỡ thiết bị. Vui lòng thử lại.', 'error');
        if (button) setButtonBusy(button, false, 'Đang gỡ…', 'Gỡ thiết bị');
    }
}

async function restoreDevice(activationId) {
    const license = getLicenseById(adminState.deviceLicenseId);
    if (!license) return;
    const activation = (license.activations || []).find(item => normalizeId(item.id) === normalizeId(activationId));
    if (!activation || !isRevokedActivation(activation)) return;
    const deviceName = activation.machine_name || getOriginalMachineId(activation) || 'thiết bị này';
    if (!window.confirm(`Cho phép “${deviceName}” đăng nhập lại bằng key ${license.license_key}?`)) return;

    const button = document.querySelector(`.restore-device-button[data-activation-id="${CSS.escape(normalizeId(activationId))}"]`);
    if (button) setButtonBusy(button, true, 'Đang mở…', 'Cho phép lại');
    try {
        await apiRequest(`activations?id=eq.${encodeURIComponent(normalizeId(activationId))}`, { method: 'DELETE' });
        await fetchLicenses({ quiet: true });
        const updatedLicense = getLicenseById(adminState.deviceLicenseId);
        if (updatedLicense) renderDevicesModal(updatedLicense);
        showToast('Đã cho phép thiết bị đăng nhập lại.', 'success');
    } catch (error) {
        console.error('[Admin] Không thể cho phép lại thiết bị:', error);
        showToast('Không thể cho phép lại thiết bị. Vui lòng thử lại.', 'error');
        if (button) setButtonBusy(button, false, 'Đang mở…', 'Cho phép lại');
    }
}

function handleNavigation(target) {
    adminState.activeNav = target;
    if (target === 'overview') {
        adminState.filter = 'all';
        adminState.currentPage = 1;
        renderDashboard();
        document.getElementById('overviewSection').scrollIntoView({ behavior: 'smooth', block: 'start' });
    } else {
        const filterMap = {
            licenses: 'all',
            active: 'active',
            expiring: 'expiring',
            devices: 'withDevices'
        };
        setFilter(filterMap[target] || 'all', { keepNav: true });
        document.getElementById('licenseSection').scrollIntoView({ behavior: 'smooth', block: 'start' });
    }
    closeSidebar();
}

function openSidebar() {
    const sidebar = document.getElementById('sidebar');
    const scrim = document.getElementById('sidebarScrim');
    sidebar.classList.add('open');
    scrim.hidden = false;
    document.getElementById('mobileMenuButton').setAttribute('aria-expanded', 'true');
}

function closeSidebar() {
    document.getElementById('sidebar').classList.remove('open');
    document.getElementById('sidebarScrim').hidden = true;
    document.getElementById('mobileMenuButton').setAttribute('aria-expanded', 'false');
}

function registerEventListeners() {
    document.getElementById('mobileMenuButton').addEventListener('click', openSidebar);
    document.getElementById('sidebarCloseButton').addEventListener('click', closeSidebar);
    document.getElementById('sidebarScrim').addEventListener('click', closeSidebar);

    document.querySelectorAll('.nav-item').forEach(button => {
        button.addEventListener('click', () => handleNavigation(button.dataset.nav));
    });

    document.getElementById('refreshButton').addEventListener('click', () => fetchLicenses());
    document.getElementById('exportButton').addEventListener('click', exportCsv);
    document.getElementById('createLicenseButton').addEventListener('click', openCreateModal);

    document.getElementById('searchInput').addEventListener('input', event => {
        clearTimeout(searchTimer);
        searchTimer = setTimeout(() => {
            adminState.query = event.target.value.trim();
            adminState.currentPage = 1;
            adminState.activeNav = 'licenses';
            renderDashboard();
        }, 120);
    });

    document.getElementById('sortSelect').addEventListener('change', event => {
        adminState.sort = event.target.value;
        adminState.currentPage = 1;
        renderLicenseTable();
    });

    document.getElementById('productFilter').addEventListener('change', event => {
        adminState.product = event.target.value;
        adminState.currentPage = 1;
        adminState.activeNav = 'licenses';
        renderDashboard();
    });

    document.getElementById('pageSizeSelect').addEventListener('change', event => {
        adminState.pageSize = Number.parseInt(event.target.value, 10) || 10;
        adminState.currentPage = 1;
        renderLicenseTable();
    });

    document.querySelectorAll('.filter-tab').forEach(button => {
        button.addEventListener('click', () => setFilter(button.dataset.filter));
    });

    document.getElementById('selectAll').addEventListener('change', event => toggleSelectAll(event.target.checked));
    document.getElementById('clearSelectionButton').addEventListener('click', clearSelection);
    document.getElementById('bulkEditButton').addEventListener('click', editSelectedLicense);
    document.getElementById('bulkRevokeButton').addEventListener('click', revokeSelectedLicenses);
    document.getElementById('bulkDeleteButton').addEventListener('click', deleteSelectedLicenses);

    document.getElementById('licenseList').addEventListener('change', event => {
        const checkbox = event.target.closest('.row-checkbox');
        if (checkbox) toggleSelection(checkbox.dataset.id, checkbox.checked);
    });

    document.getElementById('licenseList').addEventListener('click', event => {
        const copyButton = event.target.closest('.copy-license-btn');
        if (copyButton) {
            const license = getLicenseById(copyButton.dataset.id);
            if (license) copyText(license.license_key);
            return;
        }
        const deviceButton = event.target.closest('.device-link');
        if (deviceButton) {
            showDevicesModal(deviceButton.dataset.id);
            return;
        }
        const detailButton = event.target.closest('.detail-link');
        if (detailButton) {
            openLicenseDetails(detailButton.dataset.id);
            return;
        }
        if (event.target.closest('.retry-button')) {
            fetchLicenses();
            return;
        }
        if (event.target.closest('.empty-create-button')) {
            openCreateModal();
            return;
        }
        if (event.target.closest('.clear-filter-button')) clearFilters();
    });

    document.getElementById('pagination').addEventListener('click', event => {
        const button = event.target.closest('.page-button[data-page]');
        if (!button || button.disabled) return;
        setPage(Number.parseInt(button.dataset.page, 10));
    });

    document.getElementById('createLicenseForm').addEventListener('submit', createLicense);
    document.getElementById('editLicenseForm').addEventListener('submit', saveEditLicense);

    document.querySelectorAll('[data-close-modal]').forEach(button => {
        button.addEventListener('click', () => closeModal(button.dataset.closeModal));
    });

    document.querySelectorAll('.modal-overlay').forEach(overlay => {
        overlay.addEventListener('mousedown', event => {
            if (event.target === overlay) closeModal(overlay.id);
        });
    });

    document.getElementById('detailsCopyButton').addEventListener('click', () => {
        const license = getLicenseById(adminState.detailLicenseId);
        if (license) copyText(license.license_key);
    });
    document.getElementById('detailsEditButton').addEventListener('click', () => {
        const id = adminState.detailLicenseId;
        closeModal('detailsModal', { restoreFocus: false, immediate: true });
        openEditModal(id);
    });
    document.getElementById('detailsToggleButton').addEventListener('click', () => toggleLicense(adminState.detailLicenseId));

    document.getElementById('devicesModalBody').addEventListener('click', event => {
        const button = event.target.closest('.remove-device-button');
        if (button) removeDevice(button.dataset.activationId);
        const restoreButton = event.target.closest('.restore-device-button');
        if (restoreButton) restoreDevice(restoreButton.dataset.activationId);
    });

    document.addEventListener('keydown', event => {
        if (event.key === 'Escape') {
            if (activeModal) closeModal(activeModal.id);
            else closeSidebar();
            return;
        }
        trapModalFocus(event);
    });
}

function initializeAdmin() {
    registerEventListeners();
    renderDashboard();
    fetchLicenses();
}

if (typeof document !== 'undefined') {
    document.addEventListener('DOMContentLoaded', initializeAdmin, { once: true });
}

if (typeof module !== 'undefined' && module.exports) {
    module.exports = {
        escapeHtml,
        normalizeId,
        parseDate,
        isLifetimeLicense,
        getLicenseStatus,
        getStatusLabel,
        formatDate,
        formatDateTime,
        getExpiryCaption,
        getActivationCount,
        isRevokedActivation,
        getActiveActivations,
        getOriginalMachineId,
        getProductById,
        getLicenseProduct,
        matchesSearch,
        filterAndSortLicenses,
        paginateRecords,
        csvEscape,
        buildCsv,
        generateKey,
        getExpirationFromDuration
    };
}
