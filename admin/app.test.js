const assert = require('node:assert/strict');
const admin = require('./app.js');

const xepAnhKey = admin.generateKey('xep-anh-a3');
const thManagerKey = admin.generateKey('th-manager');

assert.match(xepAnhKey, /^XAA3(?:-[A-HJ-NP-Z2-9]{4}){4}$/);
assert.match(thManagerKey, /^(?:[A-HJ-NP-Z2-9]{4}-){3}[A-HJ-NP-Z2-9]{4}$/);
assert.equal(admin.getLicenseProduct({ license_key: xepAnhKey }).id, 'xep-anh-a3');
assert.equal(admin.getLicenseProduct({ license_key: thManagerKey }).id, 'th-manager');
assert.equal(admin.getLicenseProduct({ license_key: 'LEGACY-KEY' }).id, 'th-manager');

const filtered = admin.filterAndSortLicenses([
    { license_key: xepAnhKey, customer_name: 'A' },
    { license_key: thManagerKey, customer_name: 'B' }
], { product: 'xep-anh-a3' });

assert.equal(filtered.length, 1);
assert.equal(filtered[0].license_key, xepAnhKey);
assert.match(admin.buildCsv(filtered), /Xếp ảnh A3/);

const activeDevice = { machine_id: 'XAA3-MAC-DEVICE-1' };
const revokedDevice = { machine_id: 'REVOKED::XAA3-MAC-DEVICE-2' };
const licenseWithRevokedDevice = { activations: [activeDevice, revokedDevice] };
assert.equal(admin.isRevokedActivation(activeDevice), false);
assert.equal(admin.isRevokedActivation(revokedDevice), true);
assert.equal(admin.getOriginalMachineId(revokedDevice), 'XAA3-MAC-DEVICE-2');
assert.equal(admin.getActivationCount(licenseWithRevokedDevice), 1);
assert.deepEqual(admin.getActiveActivations(licenseWithRevokedDevice), [activeDevice]);

console.log('Admin product license tests passed');
