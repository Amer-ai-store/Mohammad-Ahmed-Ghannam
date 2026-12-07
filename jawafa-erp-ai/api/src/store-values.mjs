import { createHash } from 'node:crypto';

export class StoreError extends Error {
  constructor(status, code) {
    super(code);
    this.status = status;
  }
}

export function assertStore(condition, code, status = 422) {
  if (!condition) throw new StoreError(status, code);
}

export const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
const CONTROL = /[\u0000-\u001f\u007f]/u;
export function label(value, field, max = 80) {
  assertStore(typeof value === 'string' && value.trim().length > 0 &&
    value.trim().length <= max && !CONTROL.test(value), 'INVALID_' + field);
  return value.trim();
}

export function id(value, field) {
  assertStore(typeof value === 'string' && UUID.test(value), 'INVALID_' + field);
  return value.toLowerCase();
}

export function count(value, field, min = 0n) {
  assertStore((typeof value === 'string' && /^[0-9]{1,15}$/.test(value)) ||
    (typeof value === 'number' && Number.isSafeInteger(value)), 'INVALID_' + field);
  const result = BigInt(value);
  assertStore(result >= min && result <= 999999999999999n, 'INVALID_' + field);
  return result;
}

export function rows(value, field, min = 1, max = 100) {
  assertStore(Array.isArray(value) && value.length >= min && value.length <= max &&
    value.every(row => row && typeof row === 'object' && !Array.isArray(row)), 'INVALID_' + field);
  return value;
}

export function dateLabel(value) {
  assertStore(typeof value === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(value) &&
    Number.isFinite(Date.parse(value)) && new Date(value).toISOString().startsWith(value + 'T'),
  'INVALID_DATE');
  return value;
}

export function divideRounded(value, denominator) {
  return (value + denominator / 2n) / denominator;
}

const storeDayFormat = new Intl.DateTimeFormat('en', {
  timeZone: 'Asia/Amman', year: 'numeric', month: '2-digit', day: '2-digit',
  hour: '2-digit', hourCycle: 'h23',
});
export function businessDate(now = new Date()) {
  const parts = storeDayFormat.formatToParts(now);
  const get = type => parts.find(part => part.type === type).value;
  const date = [get('year'), get('month'), get('day')].join('-');
  // The civil hour 00:00–00:59 Amman belongs to the preceding trading day.
  // Do civil-date arithmetic without relying on the host's timezone.
  if (get('hour') !== '00') return date;
  const previous = new Date(date + 'T00:00:00Z');
  previous.setUTCDate(previous.getUTCDate() - 1);
  return previous.toISOString().slice(0, 10);
}

function canonical(value) {
  if (Array.isArray(value)) return value.map(canonical);
  if (value && typeof value === 'object') {
    return Object.fromEntries(Object.keys(value).sort().map(key => [key, canonical(value[key])]));
  }
  return value;
}

export function digest(value) {
  return createHash('sha256').update(JSON.stringify(canonical(value))).digest('hex');
}

export const accounts = {
  cash: '1100', card: '1110', transfer: '1120', inventory: '1200', inputTax: '1300',
  payable: '2100', outputTax: '2200', opening: '3100', sales: '4100', cost: '5100',
  generalExpense: '6100', rent: '6110', utilities: '6120', transport: '6130',
};
export const expenseAccounts = [
  accounts.generalExpense, accounts.rent, accounts.utilities, accounts.transport,
];
export const paymentMethods = ['cash', 'card', 'transfer'];

export function ledgerLines(entries) {
  const balances = new Map();
  for (const [account, signedAmount] of entries) {
    balances.set(account, (balances.get(account) ?? 0n) + signedAmount);
  }
  const lines = [...balances].filter(([, amount]) => amount !== 0n);
  assertStore(lines.reduce((sum, [, amount]) => sum + amount, 0n) === 0n,
    'UNBALANCED_JOURNAL');
  return lines.map(([account, amount]) => ({
    account, debitFils: amount > 0n ? String(amount) : '0',
    creditFils: amount < 0n ? String(-amount) : '0',
  }));
}

export function normalizePayments(input, total, refund = false) {
  const result = [];
  let applied = 0n;
  let change = 0n;
  for (const row of rows(input, 'PAYMENTS', 0, 12)) {
    const { method } = row;
    assertStore(paymentMethods.includes(method), 'INVALID_PAYMENT_METHOD');
    const amount = count(row.amountFils, 'PAYMENT_AMOUNT', 1n);
    const tendered = row.tenderedFils === undefined
      ? amount : count(row.tenderedFils, 'CASH_TENDERED', amount);
    assertStore(tendered === amount || (method === 'cash' && !refund), 'INVALID_CHANGE');
    const reference = method === 'cash' ? null : label(row.reference, 'PAYMENT_REFERENCE');
    assertStore(!reference || !/^[0-9]{13,19}$/.test(reference.replaceAll(/[ -]/g, '')),
      'PAYMENT_REFERENCE_MUST_NOT_BE_A_CARD_NUMBER');
    const channel = method === 'cash' ? null : label(row.channel, 'PAYMENT_CHANNEL', 64);
    assertStore(method === 'cash' || row.externallyConfirmed === true, 'EXTERNAL_CONFIRMATION_REQUIRED');
    assertStore(method !== 'cash' || (!row.reference && !row.channel), 'INVALID_CASH_REFERENCE');
    result.push({ method, amountFils: String(amount), reference, channel });
    applied += amount;
    change += tendered - amount;
  }
  assertStore(applied === BigInt(total), 'PAYMENTS_DO_NOT_COVER_TOTAL');
  return { payments: result, changeFils: String(change) };
}

export function totalsByMethod(payments) {
  const totals = { cash: 0n, card: 0n, transfer: 0n };
  for (const payment of payments) totals[payment.method] += BigInt(payment.amountFils);
  return totals;
}
