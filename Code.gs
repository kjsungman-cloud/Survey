const OPTIONS = {
  "time": [
    "30분 미만",
    "30분~1시간",
    "1~2시간",
    "2시간 이상"
  ],
  "apps": [
    "ChatGPT",
    "Microsoft Copilot",
    "Gemini",
    "Claude",
    "Perplexity",
    "기타"
  ],
  "paid": [
    "무료만 이용",
    "무료+유료 이용",
    "유료만 이용"
  ],
  "tier": [
    "개인 기본 유료",
    "개인 고급 유료",
    "기업/팀 요금제",
    "잘 모르겠다"
  ],
  "limit": [
    "없음",
    "드물게",
    "가끔",
    "자주"
  ],
  "keep": [
    "유지",
    "해지/무료 전환",
    "잘 모르겠다"
  ],
  "purpose": [
    "업무 중심",
    "업무·비업무 비슷",
    "비업무 중심"
  ],
  "market": [
    "1개 기업 중심",
    "2개 기업 중심",
    "다수 기업 경쟁",
    "잘 모르겠다"
  ]
};
const OPTIONAL = ['tier', 'limit', 'keep'];
const HEADERS = ['createdAt', 'deviceId', 'time', 'appCount', 'apps', 'paid', ...OPTIONAL, 'purpose', 'market'];

function doGet() {
  return handle(() => ({ok: true, summary: summarize(responseSheet())}));
}

function doPost(e) {
  return handle(() => {
    const p = validate(JSON.parse(e.postData.contents));
    const lock = LockService.getScriptLock();
    lock.waitLock(15000);
    try {
      const sheet = responseSheet();
      const last = sheet.getLastRow();
      const duplicate = last > 1 && Boolean(sheet.getRange(2, 2, last - 1, 1)
        .createTextFinder(p.deviceId).matchEntireCell(true).findNext());
      if (!duplicate) {
        sheet.appendRow([new Date(), ...HEADERS.slice(1).map(key => p[key])]);
        SpreadsheetApp.flush();
      }
      return {ok: true, duplicate};
    } finally {
      lock.releaseLock();
    }
  });
}

function handle(action) {
  let result;
  try {
    result = action();
  } catch (error) {
    console.error(error);
    result = {ok: false, message: '요청을 처리하지 못했습니다. 잠시 후 다시 시도해 주세요.'};
  }
  return ContentService.createTextOutput(JSON.stringify(result)).setMimeType(ContentService.MimeType.JSON);
}

function responseSheet() {
  const id = PropertiesService.getScriptProperties().getProperty('SPREADSHEET_ID');
  const sheet = SpreadsheetApp.openById(id).getSheetByName('Responses');
  if (!sheet || sheet.getRange(1, 1, 1, HEADERS.length).getValues()[0].join('|') !== HEADERS.join('|')) {
    throw new Error('Responses sheet headers are missing or invalid');
  }
  return sheet;
}

function setup() {
  const id = PropertiesService.getScriptProperties().getProperty('SPREADSHEET_ID');
  const book = SpreadsheetApp.openById(id);
  const sheet = book.getSheetByName('Responses') || book.insertSheet('Responses');
  if (sheet.getLastRow() === 0) {
    sheet.appendRow(HEADERS);
    sheet.setFrozenRows(1);
  }
  responseSheet();
}

function validate(p) {
  if (typeof p.deviceId !== 'string' || !/^[a-z0-9-]{8,80}$/.test(p.deviceId) ||
      !Number.isInteger(p.appCount) || p.appCount < 0 || p.appCount > 50) {
    throw new Error('Invalid device ID or app count');
  }
  for (const [key, values] of Object.entries(OPTIONS)) {
    if (key === 'apps') {
      const apps = typeof p.apps === 'string' ? p.apps.split('|') : [];
      if (!apps.length || new Set(apps).size !== apps.length || apps.some(app => !values.includes(app))) {
        throw new Error('Invalid apps');
      }
    } else if (OPTIONAL.includes(key) && p.paid === '무료만 이용') {
      p[key] = '해당없음';
    } else if (!values.includes(p[key])) {
      throw new Error('Invalid answer');
    }
  }
  return p;
}

function summarize(sheet) {
  const last = sheet.getLastRow();
  const rows = last > 1 ? sheet.getRange(2, 1, last - 1, HEADERS.length).getValues().filter(row => row[1]) : [];
  const summary = {total: rows.length, paidTotal: 0, appCount: {}};
  for (const [key, values] of Object.entries(OPTIONS)) {
    summary[key] = Object.fromEntries(values.map(value => [value, 0]));
  }
  for (const row of rows) {
    if (row[5] !== '무료만 이용') summary.paidTotal++;
    for (const key of ['appCount', ...Object.keys(OPTIONS)]) {
      const value = row[HEADERS.indexOf(key)];
      const counts = summary[key];
      if (key === 'appCount') {
        counts[value + '개'] = (counts[value + '개'] || 0) + 1;
      } else {
        for (const answer of String(value).split('|')) {
          if (Object.prototype.hasOwnProperty.call(counts, answer)) counts[answer]++;
        }
      }
    }
  }
  return summary;
}
