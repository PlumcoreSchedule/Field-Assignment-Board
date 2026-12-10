# Look Ahead reminder: creates the files and sends them to Firebase. Paste this whole file into Google Cloud Shell.
set -e
rm -rf ~/lookahead-reminder && mkdir -p ~/lookahead-reminder/functions && cd ~/lookahead-reminder
cat > firebase.json <<'FILE_END_MARKER'
{
  "functions": [
    { "source": "functions", "codebase": "default" }
  ]
}
FILE_END_MARKER
cat > .firebaserc <<'FILE_END_MARKER'
{ "projects": { "default": "plumcore-assignment-board" } }
FILE_END_MARKER
cat > functions/package.json <<'FILE_END_MARKER'
{
  "name": "plumcore-lookahead-reminder",
  "private": true,
  "main": "index.js",
  "engines": { "node": "20" },
  "dependencies": {
    "firebase-admin": "^12.7.0",
    "firebase-functions": "^6.1.0"
  }
}
FILE_END_MARKER
cat > functions/reminder.js <<'FILE_END_MARKER'
'use strict';
// Pure logic for the 5/8 Look Ahead reminder (no Firebase in here, so it can be tested on its own).

var ISO_RE = /^\d{4}-\d{2}-\d{2}$/;

// Today's date in Central time as YYYY-MM-DD (handles daylight saving automatically).
function todayInCentral(now) {
  var parts = new Intl.DateTimeFormat('en-US', {
    timeZone: 'America/Chicago', year: 'numeric', month: '2-digit', day: '2-digit'
  }).formatToParts(now);
  var o = {};
  parts.forEach(function (p) { o[p.type] = p.value; });
  return o.year + '-' + o.month + '-' + o.day;
}

function usDate(iso) {
  var p = iso.split('-');
  return parseInt(p[1], 10) + '/' + parseInt(p[2], 10) + '/' + p[0];
}

function clean(v, max) {
  return (typeof v === 'string' ? v : '').trim().slice(0, max);
}

// Jobs on the Look Ahead list whose start date is exactly today.
function dueToday(items, todayIso) {
  var out = [];
  (Array.isArray(items) ? items : []).forEach(function (it) {
    if (!it || typeof it.startDate !== 'string' || !ISO_RE.test(it.startDate)) return;
    if (it.startDate !== todayIso) return;
    out.push(it);
  });
  return out;
}

function buildMessage(it) {
  var job = clean(it.job, 120) || '(no job name)';
  var lines = [
    'Project reminder: this job reaches its start date today.',
    '',
    'Job: ' + job,
    'Start date: ' + usDate(it.startDate),
    'Contractor: ' + (clean(it.contractor, 120) || '-'),
    'Contact: ' + (clean(it.contact, 120) || '-'),
    'Contact phone: ' + (clean(it.contactPhone, 40) || '-'),
    'PM: ' + (clean(it.pm, 120) || '-')
  ];
  return { job: job, subject: 'Project Reminder - ' + job + ' starts today (' + usDate(it.startDate) + ')', text: lines.join('\n') };
}

module.exports = { todayInCentral: todayInCentral, dueToday: dueToday, buildMessage: buildMessage, usDate: usDate };
FILE_END_MARKER
cat > functions/index.js <<'FILE_END_MARKER'
'use strict';
// Sends the 5/8 Look Ahead reminder: every morning at 4:30am Central, each job on the
// Look Ahead list whose start date is today gets one email to 5-8@plumcore.com.
// Reads projects/lookahead58 (field "items"); never writes to it. A small "reminderLog"
// record per job per day stops the same reminder from going out twice.

var onSchedule = require('firebase-functions/v2/scheduler').onSchedule;
var defineSecret = require('firebase-functions/params').defineSecret;
var admin = require('firebase-admin');
var reminder = require('./reminder');

admin.initializeApp();

var EMAILJS_PRIVATE_KEY = defineSecret('EMAILJS_PRIVATE_KEY');

var RECIPIENT = '5-8@plumcore.com';
var EMAILJS_SERVICE_ID = 'service_1o4zk4d';
var EMAILJS_PUBLIC_KEY = 'Sq4SfnwJSCvyGlVB_';
var EMAILJS_TEMPLATE_ID = 'template_5wpq98f';

async function sendEmail(msg, job) {
  var res = await fetch('https://api.emailjs.com/api/v1.0/email/send', {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({
      service_id: EMAILJS_SERVICE_ID,
      template_id: EMAILJS_TEMPLATE_ID,
      user_id: EMAILJS_PUBLIC_KEY,
      accessToken: EMAILJS_PRIVATE_KEY.value(),
      template_params: {
        to_email: RECIPIENT,
        subject: msg.subject,
        job_name: msg.job,
        work_date: reminder.usDate(job.startDate),
        request_type: 'Project Reminder',
        full_ticket_text: msg.text
      }
    })
  });
  if (!res.ok) throw new Error('EmailJS ' + res.status + ': ' + (await res.text()).slice(0, 200));
}

exports.lookAheadReminder = onSchedule(
  { schedule: '30 4 * * *', timeZone: 'America/Chicago', secrets: [EMAILJS_PRIVATE_KEY], retryCount: 0 },
  async function () {
    var db = admin.firestore();
    var today = reminder.todayInCentral(new Date());
    var snap = await db.collection('projects').doc('lookahead58').get();
    var due = reminder.dueToday(snap.exists ? snap.data().items : [], today);
    console.log('Look Ahead reminder for ' + today + ': ' + due.length + ' job(s) due');
    for (var i = 0; i < due.length; i++) {
      var it = due[i];
      var logRef = db.collection('reminderLog').doc('la58-' + today + '-' + String(it.id || i).replace(/[^A-Za-z0-9_-]/g, '_'));
      var already = await logRef.get();
      if (already.exists) { console.log('Already sent: ' + it.id); continue; }
      var msg = reminder.buildMessage(it);
      try {
        await sendEmail(msg, it);
        await logRef.set({ sentAt: admin.firestore.FieldValue.serverTimestamp(), job: msg.job, to: RECIPIENT });
        console.log('Sent reminder for: ' + msg.job);
      } catch (err) {
        console.error('Reminder failed for ' + msg.job + ':', err.message);
      }
    }
  }
);
FILE_END_MARKER
cat > functions/test.js <<'FILE_END_MARKER'
var r = require('./reminder'), assert = require('assert');
// Central time: 4:30am CST (UTC-6) and CDT (UTC-5), and date rollover
assert.strictEqual(r.todayInCentral(new Date('2026-12-10T10:30:00Z')), '2026-12-10'); // 4:30am CST
assert.strictEqual(r.todayInCentral(new Date('2026-07-10T09:30:00Z')), '2026-07-10'); // 4:30am CDT
assert.strictEqual(r.todayInCentral(new Date('2026-12-10T05:59:00Z')), '2026-12-09'); // still 11:59pm previous day
var items = [
  { id: 'a', job: 'Today Job', startDate: '2026-12-10', contractor: 'Acme', contact: 'Bob', contactPhone: '555', pm: 'Jon' },
  { id: 'b', job: 'Tomorrow', startDate: '2026-12-11' },
  { id: 'c', job: 'Yesterday', startDate: '2026-12-09' },
  { id: 'd', job: 'Blank date', startDate: '' },
  { id: 'e', job: 'Bad', startDate: 'soon' },
  null, { id: 'f', job: 'Today 2', startDate: '2026-12-10' }
];
var due = r.dueToday(items, '2026-12-10');
assert.deepStrictEqual(due.map(function (x) { return x.id; }), ['a', 'f']);
var m = r.buildMessage(due[0]);
assert.strictEqual(m.subject, 'Project Reminder - Today Job starts today (12/10/2026)');
assert.ok(m.text.indexOf('Contractor: Acme') > -1 && m.text.indexOf('PM: Jon') > -1);
assert.ok(r.buildMessage(due[1]).text.indexOf('Contractor: -') > -1);
assert.deepStrictEqual(r.dueToday(undefined, '2026-12-10'), []);
console.log('all reminder tests passed');
FILE_END_MARKER
cd functions && npm install --silent && node test.js && cd ..
echo "--- Step 1 of 3: sign in to Firebase (open the link it shows, sign in, paste the code back) ---"
firebase login --no-localhost
echo "--- Step 2 of 3: paste your EmailJS private key when asked (it will not show on screen), then press Enter ---"
firebase functions:secrets:set EMAILJS_PRIVATE_KEY --project plumcore-assignment-board
echo "--- Step 3 of 3: sending the reminder to Firebase (say Yes if it asks to turn on services) ---"
firebase deploy --only functions --force --project plumcore-assignment-board
