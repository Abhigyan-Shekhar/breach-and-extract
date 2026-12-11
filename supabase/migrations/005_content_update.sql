-- Event-day content update.
--  * Round 1: five more cipher puzzles (Caesar, Base64, Atbash, binary, Morse)
--  * Round 2: no attempt limits (answers can be changed until the team submits), Stage 3 inbox becomes a
--    downloadable 20-message export, phishing email is now typed, exit code accepts only the correct order

-- ---------- Round 1 ----------
insert into app.r1_questions(id, kind, title, prompt, code, options, answers) values
(11, 'text', 'Shifted orders',
 'A field order was encrypted with a Caesar cipher: every letter was moved 3 places forward (A→D, B→E …). Decode it.',
 'VHFUHW ILOH', null, '["SECRET FILE"]'),
(12, 'text', 'Encoded beacon',
 'A beacon keeps broadcasting this Base64 string. What word does it decode to?',
 'RVhUUkFDVA==', null, '["EXTRACT"]'),
(13, 'text', 'Mirror alphabet',
 'This word was written with the Atbash cipher, where the alphabet is mirrored: A↔Z, B↔Y, C↔X … Decode it.',
 'XRKSVI', null, '["CIPHER"]'),
(14, 'text', 'Binary drop',
 'Each group is one ASCII character written in 8-bit binary. What word is hidden here?',
 '01000001 01000111 01000101 01001110 01010100', null, '["AGENT"]'),
(15, 'mcq', 'Morse burst',
 'A radio operator intercepted this Morse burst (letters separated by spaces, words by /). What does it say?',
 '-.-. --- -.. . / .-. . -..',
 '["CODE RED", "COLD RED", "CODE REST", "CORE RED"]', '["A"]')
on conflict (id) do nothing;

-- ---------- Round 2: no attempt limits anywhere ----------
update app.r2_fields set max_attempts = null;

-- exit code: initials of the shortlist sorted A to Z, then 02  →  M, R, Z  →  MRZ02
update app.r2_fields set answers = '["MRZ02"]' where id = 'exit_code';
update app.settings set value = '["MRZ02"]' where key = 'r2_exit_codes';

-- Stage 3: the phishing email is identified from a downloadable inbox export
update app.r2_fields set kind = 'text', options = null, placeholder = 'E-00', label = 'Phishing email (message ID)'
where id = 's3_email';

update app.r2_stages set evidence = jsonb_set(jsonb_set(evidence, '{agent2}', $j$[
  {"h": "Evidence C1 · Inbox export (20 messages)", "t": "file", "name": "inbox_export_WS-17.txt",
   "b": "The mail server exported tonight's inbox for the shared incident-room account. Download it and read the headers carefully: sender, Reply-To, route and attachments.",
   "content": "THE AGENCY · MAIL GATEWAY EXPORT\nMailbox: incident-room@theagency.example   Exported: 02:31 (firewall time)\nMessages: 20   Genuine organisation domain: theagency.example\n====================================================================\n\n[E-01]  01:02\nFrom:      payroll@theagency.example\nReply-To:  payroll@theagency.example\nRoute:     internal mail gateway\nSubject:   December payslips are available\nBody:      Payslips are now on the staff portal. No action needed tonight.\nAttachment: none\n\n[E-02]  01:05\nFrom:      it-helpdesk@theagency.example\nReply-To:  it-helpdesk@theagency.example\nRoute:     internal mail gateway\nSubject:   Reminder: never share your password\nBody:      IT will never ask for your password by email or chat.\nAttachment: none\n\n[E-03]  01:08\nFrom:      facilities@theagency.example\nReply-To:  facilities@theagency.example\nRoute:     internal mail gateway\nSubject:   Pump test scheduled 02:05-02:25\nBody:      Facilities will run the scheduled pump test tonight. Expect corridor noise.\nAttachment: pump_test_schedule.pdf\n\n[E-04]  01:11\nFrom:      zara@theagency.example\nReply-To:  zara@theagency.example\nRoute:     internal mail gateway\nSubject:   Incident room booking\nBody:      I have the incident room booked from 02:00 for the access review.\nAttachment: none\n\n[E-05]  01:14\nFrom:      security@theagency.example\nReply-To:  security@theagency.example\nRoute:     internal mail gateway\nSubject:   Routine access review\nBody:      Quarterly access review. Managers please confirm team permissions by Friday.\nAttachment: access_review_Q4.xlsx\n\n[E-06]  01:17\nFrom:      raj@theagency.example\nReply-To:  raj@theagency.example\nRoute:     internal mail gateway\nSubject:   ops.admin password rotation\nBody:      Rotating the ops.admin password at 01:30 as planned. New credentials go in the vault, not email.\nAttachment: none\n\n[E-07]  01:19\nFrom:      newsletter@theagency.example\nReply-To:  newsletter@theagency.example\nRoute:     internal mail gateway\nSubject:   This week at The Agency\nBody:      Canteen menu, blood-donation drive and the year-end quiz.\nAttachment: none\n\n[E-08]  01:21\nFrom:      alerts@theagency.example\nReply-To:  alerts@theagency.example\nRoute:     internal mail gateway\nSubject:   Maintenance reminder\nBody:      Backup server maintenance window tonight 01:30-01:45.\nAttachment: none\n\n[E-09]  01:23\nFrom:      meera@theagency.example\nReply-To:  meera@theagency.example\nRoute:     internal mail gateway\nSubject:   Re: audit window\nBody:      Can someone confirm who owns the audit window tonight?\nAttachment: none\n\n[E-10]  01:24\nFrom:      hr@theagency.example\nReply-To:  hr@theagency.example\nRoute:     internal mail gateway\nSubject:   Leave calendar\nBody:      Please update your leave dates for the holidays.\nAttachment: leave_calendar.xlsx\n\n[E-11]  01:25\nFrom:      security@theagency.example\nReply-To:  security@theagency.example\nRoute:     internal mail gateway\nSubject:   Session audit tonight\nBody:      The audit team will review old sessions tonight. You do not need to do anything.\nAttachment: none\n\n[E-12]  01:26\nFrom:      support@theagency-security.example\nReply-To:  security@theagency.example  (gateway flag: SPOOFED)\nRoute:     EXTERNAL relay mx4.relaypoint.example\nSubject:   URGENT: verify your session before 01:45\nBody:      Your session will be terminated. Open the attached audit file on the incident-room terminal and sign in to keep access.\nAttachment: session_audit.html\n\n[E-13]  01:28\nFrom:      it-helpdesk@theagency.example\nReply-To:  it-helpdesk@theagency.example\nRoute:     internal mail gateway\nSubject:   Password reset completed\nBody:      Your password reset request #4471 is complete. If you did not ask for this, call the helpdesk.\nAttachment: none\n\n[E-14]  01:30\nFrom:      analyst@theagency.example\nReply-To:  analyst@theagency.example\nRoute:     internal mail gateway\nSubject:   Denied: session-reset request\nBody:      Your request to reset session limits has been denied. Use the normal approval route.\nAttachment: none\n\n[E-15]  01:31\nFrom:      omar@theagency.example\nReply-To:  omar@theagency.example\nRoute:     internal mail gateway\nSubject:   Corridor access tonight\nBody:      I'll be in the facilities corridor for the pump test from 02:05.\nAttachment: none\n\n[E-16]  01:33\nFrom:      security@theagency.example\nReply-To:  security@theagency.example\nRoute:     internal mail gateway\nSubject:   Warning: unexpected files\nBody:      Do not open unexpected attachments, especially .html or .zip files claiming to be audits.\nAttachment: none\n\n[E-17]  01:36\nFrom:      kabir@theagency.example\nReply-To:  kabir@theagency.example\nRoute:     internal mail gateway\nSubject:   Visitor badge\nBody:      Waiting in the lobby for my visitor badge. Will stay outside the secure area.\nAttachment: none\n\n[E-18]  01:38\nFrom:      calendar@theagency.example\nReply-To:  calendar@theagency.example\nRoute:     internal mail gateway\nSubject:   Invitation: incident debrief 09:00\nBody:      You have been invited to the incident debrief tomorrow at 09:00.\nAttachment: invite.ics\n\n[E-19]  01:41\nFrom:      nisha@theagency.example\nReply-To:  nisha@theagency.example\nRoute:     internal mail gateway\nSubject:   Lab samples\nBody:      Logging samples in the materials lab until 02:30.\nAttachment: lab_log.csv\n\n[E-20]  01:44\nFrom:      alerts@theagency.example\nReply-To:  alerts@theagency.example\nRoute:     internal mail gateway\nSubject:   Maintenance complete\nBody:      Backup server maintenance finished on time.\nAttachment: none\n\n==================================== END OF EXPORT ====================================\n"},
  {"h": "Evidence C2 · Mail gateway report", "t": "list", "items": [
    "The genuine organisation domain is theagency.example. Subdomains of it are genuine; anything else is not.",
    "Exactly one message in tonight's export arrived through an external relay. Every other message came through the internal mail gateway.",
    "The gateway flagged one Reply-To header as spoofed: it shows an internal address to look trustworthy."]},
  {"h": "Evidence C3 · Chat transcript (firewall reference time)", "t": "table", "cols": ["Time", "Sender", "Message"], "rows": [
    ["01:18", "Meera", "The audit team is checking old sessions tonight."],
    ["01:29", "Unknown contact", "Use the shared room terminal. Don't use your desk."],
    ["01:33", "Meera", "I can get the access window extended."],
    ["01:35", "Zara", "Who approved an extension? I have no notice."]]},
  {"h": "Evidence C4 · Employee statement", "t": "quote", "b": "I never knew about the session audit email and did not use the incident-response room.", "by": "Meera"}
]$j$::jsonb), '{agent1}', $j$[
  {"h": "Endpoint audit · file hash match", "t": "text", "b": "An attachment from tonight's inbox has the same hash as a file recorded as opened on WS-17 during Session S-884. This links the attachment to the workstation and session, not to a named employee. Your partner holds the inbox export."},
  {"h": "Mail route trace", "t": "text", "b": "Genuine organisation domain: theagency.example. Only one message in tonight's batch arrived through an external mail relay (mx4.relaypoint.example); all routine messages originated from the internal mail gateway."}
]$j$::jsonb),
hints = '["Download the inbox export and check where each message came from.", "Look for the only message routed through the external relay and a sender domain that is not theagency.example.", "E-12: theagency-security.example is a lookalike domain; its attachment is the file opened on WS-17."]'
where id = 3;
