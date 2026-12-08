import { PGlite } from '@electric-sql/pglite';
import { pgcrypto } from '@electric-sql/pglite/contrib/pgcrypto';
import { readFile, readdir, writeFile } from 'node:fs/promises';
import assert from 'node:assert/strict';
import { createHash, createHmac } from 'node:crypto';

// Real PostgreSQL SQL/RLS execution in WASM. Auth and Storage tables are minimal
// test doubles, not the Supabase HTTP/Auth/Storage services or a deployed project.
const db = new PGlite({extensions: {pgcrypto}});
let assertions = 0;
const check = (value, expected, label) => { assert.deepEqual(value, expected, label); assertions++; };
const users = {
  survivor: '00000000-0000-4000-8000-000000000001',
  caregiver: '00000000-0000-4000-8000-000000000002',
  clinician: '00000000-0000-4000-8000-000000000003',
  physician: '00000000-0000-4000-8000-000000000006',
  outsider: '00000000-0000-4000-8000-000000000004',
  unconfirmed: '00000000-0000-4000-8000-000000000005'
};
async function as(who, sql, params = []) {
  await db.exec('reset role');
  await db.query("select set_config('request.jwt.claim.sub', $1, false)", [users[who] ?? '']);
  await db.exec('set role ' + (who === 'anon' ? 'anon' : 'authenticated'));
  try { return await db.query(sql, params); } finally { await db.exec('reset role'); }
}
async function denied(who, sql, params = []) {
  let rejected = false;
  try { await as(who, sql, params); } catch (error) { rejected = error.code === '42501'; }
  check(rejected, true, `${who} must be denied: ${sql.slice(0,80)}`);
}
async function rejects(who, sql, params = []) {
  let rejected = false; try { await as(who, sql, params); } catch { rejected = true; }
  check(rejected, true, 'invalid call must fail');
}
const kinds = ['symptoms','observations','notes','attachments'];
const id = (i) => `10000000-0000-4000-8000-${String(i).padStart(12,'0')}`;
let sequence = 0;
try {
  await db.exec(`
    create role anon nologin;
    create role authenticated nologin;
    create role service_role nologin;
    create schema auth; create schema storage;
    create table auth.users(id uuid primary key,email text,email_confirmed_at timestamptz,raw_app_meta_data jsonb,raw_user_meta_data jsonb);
    create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid $$;
    grant usage on schema auth to anon,authenticated;
    grant execute on function auth.uid() to anon,authenticated;
    create table storage.buckets(id text primary key,name text,public boolean,file_size_limit bigint,allowed_mime_types text[]);
    create table storage.objects(id uuid primary key default gen_random_uuid(),bucket_id text references storage.buckets(id),name text,owner_id text);
    alter table storage.objects enable row level security;
    grant usage on schema storage to authenticated;
    grant select,insert,update,delete on storage.objects to authenticated;
  `);
  for (const [name, uuid] of Object.entries(users)) await db.query('insert into auth.users values ($1,$2,$3)', [uuid, `${name}@example.test`, name === 'unconfirmed' ? null : '2026-10-28T12:00:00Z']);
  const migrationDirectory = new URL('../supabase/migrations/', import.meta.url);
  const migrations = (await readdir(migrationDirectory)).filter(name => name.endsWith('.sql')).sort();
  const sql = await Promise.all(migrations.map(name => readFile(new URL(name, migrationDirectory), 'utf8')));
  const physicianMigration = migrations.findIndex(name => name.endsWith('_physician_role.sql'));
  assert.ok(physicianMigration > 0);
  await db.exec(sql.slice(0, physicianMigration).join('\n'));
  const circle = (await as('survivor', "select public.create_circle('Fictional Alex') as id")).rows[0].id;
  const mergeMigration = migrations.findIndex(name => name.endsWith('_merge_clinical_roles.sql'));
  assert.ok(mergeMigration > physicianMigration);
  await db.exec(sql.slice(physicianMigration, mergeMigration).join('\n'));
  // Seed actual pre-upgrade membership, notes and both invitation paths.
  await db.query("update auth.users set raw_user_meta_data=jsonb_build_object('steady_role', 'physician', 'keep', 'yes') where id=$1", [users.physician]);
  const oldToken = (await as('survivor', 'select public.invite_member($1,$2,$3) as token', [circle, 'physician@example.test', 'physician'])).rows[0].token;
  await as('physician', 'select public.accept_invite($1)', [oldToken]);
  await as('survivor', 'update public.circle_members set shares_survivor_profile=true where circle_id=$1 and user_id=$2', [circle, users.physician]);
  await as('survivor', 'select public.set_member_details($1,$2,$3,$4)', [circle, users.physician, 'Dr. Legacy', 'Neurologist']);
  const note = (await as('physician', "insert into public.records(circle_id,kind,author_id,title) values($1,'notes',$2,'Legacy note') returning id", [circle, users.physician])).rows[0].id;
  const pending = (await as('survivor', 'select public.invite_member($1,$2,$3) as token', [circle, 'unconfirmed@example.test', 'physician'])).rows[0].token;
  const oldCode = (await as('survivor', 'select public.create_invite_code($1,$2,$3,$4) as code', [circle, 'physician', 'Dr. Pending', 'Neurologist'])).rows[0].code;
  await as('survivor', "update public.circle_permissions set can_read=false where circle_id=$1 and role='physician' and kind='symptoms'", [circle]);
  await as('survivor', "update public.circle_permissions set can_add=false where circle_id=$1 and role='clinician' and kind='notes'", [circle]);
  await db.exec(sql.slice(mergeMigration).join('\n'));
  check((await as('physician', 'select public.my_role($1) as role', [circle])).rows[0].role, 'clinician', 'existing physician membership becomes clinician');
  check((await db.query('select shares_survivor_profile,display_name,details from public.circle_members where circle_id=$1 and user_id=$2', [circle, users.physician])).rows[0], {shares_survivor_profile:true,display_name:'Dr. Legacy',details:'Neurologist'}, 'member profile sharing and details survive');
  check((await db.query('select raw_user_meta_data from auth.users where id=$1', [users.physician])).rows[0].raw_user_meta_data, {steady_role:'clinician',keep:'yes'}, 'account metadata canonicalized without losing other fields');
  check((await as('physician', 'select author_id from public.records where id=$1', [note])).rows[0].author_id, users.physician, 'old notes retain author and access');
  check((await as('physician', "select private.allowed($1,'symptoms','read') as allowed", [circle])).rows[0].allowed, false, 'physician restriction retained');
  check((await as('physician', "select private.allowed($1,'notes','add') as allowed", [circle])).rows[0].allowed, false, 'clinician restriction retained for former physician');
  await db.query('update auth.users set email_confirmed_at=now() where id=$1', [users.unconfirmed]);
  await as('unconfirmed', 'select public.accept_invite($1)', [pending]);
  check((await as('unconfirmed', 'select public.my_role($1) as role', [circle])).rows[0].role, 'clinician', 'pending email invitation survives');
  await as('survivor', 'delete from public.circle_members where circle_id=$1 and user_id=$2', [circle, users.unconfirmed]);
  await db.query('update auth.users set email_confirmed_at=null where id=$1', [users.unconfirmed]);
  await db.query("update auth.users set raw_user_meta_data=jsonb_build_object('steady_role','physician') where id=$1", [users.outsider]);
  await as('outsider', 'select public.accept_invite_code($1)', [oldCode]);
  check((await as('outsider', 'select public.my_role($1) as role', [circle])).rows[0].role, 'clinician', 'pending code accepts cached legacy physician role');
  await denied('caregiver', 'select public.accept_invite_code($1)', [(await as('survivor', 'select public.create_invite_code($1,$2,$3,$4) as code', [circle, 'clinician', 'Dr. New', 'Nurse'])).rows[0].code]);
  const legacyCode = (await as('survivor', 'select public.create_invite_code($1,$2,$3,$4) as code', [circle, 'physician', 'Dr. Old Client', 'Neurologist'])).rows[0].code;
  check((await db.query('select role from public.circle_invitations where token_hash=private.invite_code_hash($1)', [legacyCode])).rows[0].role, 'clinician', 'old clients create canonical clinician codes');
  const legacyToken = (await as('survivor', 'select public.invite_member($1,$2,$3) as token', [circle, 'unconfirmed@example.test', 'physician'])).rows[0].token;
  check((await db.query("select role from public.circle_invitations where token_hash=encode(sha256(convert_to($1,'UTF8')),'hex')", [legacyToken])).rows[0].role, 'clinician', 'old clients create canonical email invitations');
  for (const table of ['circle_members','circle_invitations','circle_permissions']) check((await db.query('select count(*)::int as n from public.'+table+" where role='physician'")).rows[0].n, 0, 'no separate physician rows: '+table);
  // Restore defaults and remove the migration fixtures before the permission matrix.
  await as('survivor', 'delete from public.circle_members where circle_id=$1 and user_id in ($2,$3)', [circle,users.physician,users.outsider]);
  await db.query('delete from public.records where id=$1', [note]);
  await db.query('delete from public.circle_invitations where circle_id=$1', [circle]);
  await as('survivor', "update public.circle_permissions set can_read=true, can_add=(kind='notes'), can_edit=(kind='notes'), can_delete=(kind='notes') where circle_id=$1 and role='clinician'", [circle]);
  check((await as('survivor', "select * from public.circle_permissions where circle_id=$1 and role='clinician'", [circle])).rows.length, 4, 'existing circles retain clinician grants');
  console.log('PASS: migration applies in PostgreSQL (PGlite)');
  await denied('anon', 'select public.reserve_demo_signup()');
  await denied('survivor', 'select public.reserve_demo_signup()');
  await db.exec('set role service_role');
  try {
    const reserved = await db.query('select public.reserve_demo_signup() as allowed from generate_series(1,61)');
    check(reserved.rows.map(row => row.allowed), [...Array(60).fill(true), false], 'signup quota is enforced');
  } finally { await db.exec('reset role'); }
  await assert.rejects(db.query("insert into auth.users(id,email) values(gen_random_uuid(),'unmanaged@steady-demo.example')"), /demo signup screen/);
  await db.exec(`begin;
    insert into auth.users(id,email) values('00000000-0000-4000-8000-000000000020','managed@steady-demo.example');
    update auth.users set raw_app_meta_data = '{"steady_demo":true}' where email='managed@steady-demo.example';
    commit;`);
  check((await db.query("select count(*)::int as count from auth.users where email='managed@steady-demo.example'")).rows[0].count, 1, 'admin can set the demo identity in the same transaction');
  await assert.rejects(db.query("update auth.users set email='changed@example.test' where email='managed@steady-demo.example'"), /cannot be changed/);
  const other = (await as('outsider', "select public.create_circle('Other fictional circle') as id")).rows[0].id;
  check((await as('outsider', "select * from public.circle_permissions where circle_id=$1 and role='clinician'", [other])).rows.length, 4, 'new circles receive clinician grants');
  let spareCaregiverToken;
  for (const role of ['caregiver','clinician']) {
    const token = (await as('survivor', 'select public.invite_member($1,$2,$3) as token', [circle, `${role}@example.test`, role])).rows[0].token;
    if(role==='caregiver') spareCaregiverToken=(await as('survivor','select public.invite_member($1,$2,$3) as token',[circle,'caregiver@example.test','caregiver'])).rows[0].token;
    await denied('outsider', 'select public.accept_invite($1)', [token]);
    check((await as(role, 'select public.accept_invite($1) as id', [token])).rows[0].id, circle, 'matching confirmed recipient accepts');
    await denied(role, 'select public.accept_invite($1)', [token]);
  }
  await denied('anon', "select public.create_circle('No account')");
  await denied('caregiver', 'select public.invite_member($1,$2,$3)', [circle, 'outsider@example.test', 'clinician']);
  await denied('caregiver', 'insert into public.circle_members values($1,$2,$3)', [circle, users.outsider, 'clinician']);
  const ranked = [{category: 'cognitive', name: 'Mental fatigue'}, {category: 'balance', name: 'Dizziness'}];
  await as('survivor', "insert into public.survivor_profiles(user_id,display_name,injury_date,symptoms) values($1,'Fictional survivor','2025-06-20',$2)", [users.survivor, JSON.stringify(ranked)]);
  check((await as('survivor', 'select symptoms from public.survivor_profiles')).rows[0].symptoms, ranked, 'profile preserves symptom order');
  for (const role of ['caregiver', 'clinician']) {
    check((await as(role, 'select * from public.survivor_profiles')).rows.length, 0, 'circle member cannot read private profile');
    check((await as(role, "update public.survivor_profiles set display_name='Changed' returning user_id")).rows.length, 0, 'circle member cannot edit private profile');
    await denied(role, "insert into public.survivor_profiles(user_id,display_name) values($1,'Changed')", [users.survivor]);
  }
  await denied('anon', 'select * from public.survivor_profiles');
  await as('survivor', 'update public.survivor_profiles set injury_date=null, symptoms=$1', [JSON.stringify(ranked.toReversed())]);
  check((await as('survivor', 'select injury_date,symptoms from public.survivor_profiles')).rows[0],
    {injury_date: null, symptoms: ranked.toReversed()}, 'survivor can clear date and save a new order');
  const sharedProfileSQL = 'select * from public.shared_survivor_profile($1)';
  const profileGrantSQL = 'update public.circle_members set shares_survivor_profile=$1 where circle_id=$2 and user_id=$3 returning shares_survivor_profile';
  await denied('anon', sharedProfileSQL, [circle]);
  for (const role of ['caregiver', 'clinician']) {
    check((await as(role, sharedProfileSQL, [circle])).rows.length, 0, 'members start with profile sharing off');
    check((await as(role, profileGrantSQL, [true, circle, users[role]])).rows.length, 0, 'members cannot enable their own access');
    check((await as('survivor', profileGrantSQL, [true, circle, users[role]])).rows, [{shares_survivor_profile: true}], 'survivor grants access to one member');
    check((await as(role, sharedProfileSQL, [circle])).rows,
      [{injury_date: null, injury_description: '', injury_notes: '', symptoms: ranked.toReversed()}], 'member gets only injury fields and ranked symptoms');
    check((await as(role, 'select * from public.survivor_profiles')).rows.length, 0, 'shared access leaves the full profile private');
    check((await as(role, sharedProfileSQL, [other])).rows.length, 0, 'grant is scoped to the circle');
    check((await as(role === 'caregiver' ? 'clinician' : 'caregiver', sharedProfileSQL, [circle])).rows.length, 0, 'grant does not extend to other members');
    check((await as('outsider', sharedProfileSQL, [circle])).rows.length, 0, 'nonmember cannot see the shared profile');
    await as('survivor', profileGrantSQL, [false, circle, users[role]]);
    check((await as(role, sharedProfileSQL, [circle])).rows.length, 0, 'revocation takes effect with the same session');
  }
  await denied('survivor', "update public.circle_members set role='clinician' where circle_id=$1", [circle]);
  check((await as('caregiver','select * from public.circle_permissions where circle_id=$1',[circle])).rows.length,0,'shared role cannot read owner control rows');
  check((await as('outsider','select * from public.circles where id=$1',[circle])).rows.length,0,'cross-circle isolation');
  const tokenUnconfirmed = (await as('survivor','select public.invite_member($1,$2,$3) as token',[circle,'unconfirmed@example.test','caregiver'])).rows[0].token;
  await denied('unconfirmed','select public.accept_invite($1)',[tokenUnconfirmed]);
  const invitationID = (await db.query("select id from public.circle_invitations where recipient_email='unconfirmed@example.test'")).rows[0].id;
  await as('survivor','select public.revoke_invite($1)',[invitationID]);
  await db.query('update auth.users set email_confirmed_at=now() where id=$1',[users.unconfirmed]);
  await denied('unconfirmed','select public.accept_invite($1)',[tokenUnconfirmed]);
  const expiredToken=(await as('survivor','select public.invite_member($1,$2,$3) as token',[circle,'unconfirmed@example.test','clinician'])).rows[0].token;
  await db.exec("update public.circle_invitations set expires_at=now()-interval '1 hour' where recipient_email='unconfirmed@example.test'");
  await denied('unconfirmed','select public.accept_invite($1)',[expiredToken]);

  // Test defaults before changing them.
  const symptomID=id(++sequence);
  await as('survivor',"insert into public.records(id,circle_id,kind,author_id,title) values($1,$2,'symptoms',$3,'Fictional symptom')",[symptomID,circle,users.survivor]);
  check((await as('caregiver','select * from public.records where circle_id=$1',[circle])).rows.length,0,'caregiver cannot see symptom history');
  await as('caregiver',"insert into public.records(circle_id,kind,author_id,title) values($1,'observations',$2,'Fictional add without symptom read')",[circle,users.caregiver]);
  check((await as('clinician','select * from public.records where id=$1',[symptomID])).rows.length,1,'clinician default symptom read');
  await denied('caregiver',"insert into public.records(circle_id,kind,author_id,title) values($1,'notes',$2,'Denied')",[circle,users.caregiver]);

  // Execute all 16 CRUD combinations for every member role and record kind.
  let combinations=0;
  for (const role of ['caregiver','clinician']) for (const kind of kinds) for (let bits=0;bits<16;bits++) {
    const read=!!(bits&1), add=!!(bits&2), edit=read&&!!(bits&4), del=read&&!!(bits&8);
    await as('survivor','update public.circle_permissions set can_read=$1,can_add=$2,can_edit=$3,can_delete=$4 where circle_id=$5 and role=$6 and kind=$7',[read,add,!!(bits&4),!!(bits&8),circle,role,kind]);
    for (const [action,expected] of Object.entries({read,add,edit,delete:del})) check((await as(role,'select private.allowed($1,$2,$3) as allowed',[circle,kind,action])).rows[0].allowed,expected,`${role}/${kind}/${bits}/${action}`);
    const recordID=id(++sequence);
    const path=kind==='attachments' ? `${circle}/${recordID}.png` : null;
    await as('survivor', 'insert into public.records(id,circle_id,kind,author_id,title,file_path,file_name) values($1,$2,$3,$4,$5,$6,$7)',[recordID,circle,kind,users.survivor,'Fictional matrix test',path,path?'fictional.png':null]);
    check((await as(role,'select * from public.records where id=$1',[recordID])).rows.length,read?1:0,'SELECT matches grant');
    const addSQL='insert into public.records(circle_id,kind,author_id,title,file_path,file_name) values($1,$2,$3,$4,$5,$6)';
    const params=[circle,kind,users[role],'Fictional contribution',path,path?'fictional.png':null];
    if (add) { await as(role,addSQL,params); assertions++; } else await denied(role,addSQL,params);
    check((await as(role,"update public.records set body='Fictional edit' where id=$1 returning id",[recordID])).rows.length,edit?1:0,'UPDATE matches read+edit');
    check((await as(role,'delete from public.records where id=$1 returning id',[recordID])).rows.length,del?1:0,'DELETE matches read+delete');
    combinations++;
  }
  check(combinations,128,'all permission combinations executed');
  // Add-only records must work without returning private rows.
  await as('survivor',"update public.circle_permissions set can_read=false,can_add=true where circle_id=$1 and role='caregiver'",[circle]);
  await as('caregiver',"insert into public.records(circle_id,kind,author_id,title) values($1,'observations',$2,'Private history contribution')",[circle,users.caregiver]);
  check((await as('caregiver','select * from public.records where circle_id=$1',[circle])).rows.length,0,'no history or counts leaked when all reads off');
  await denied('caregiver',"insert into public.records(circle_id,kind,author_id,title) values($1,'observations',$2,'Spoofed author')",[circle,users.survivor]);
  await denied('caregiver',"insert into public.records(circle_id,kind,author_id,title) values($1,'observations',$2,'Other circle')",[other,users.caregiver]);
  await rejects('survivor',"update public.records set circle_id=$1 where id=$2",[other,symptomID]);
  await rejects('survivor',"update public.records set author_id=$1 where id=$2",[users.caregiver,symptomID]);
  const attachmentID=id(++sequence), immutablePath=`${circle}/${attachmentID}.png`;
  await as('survivor',"insert into public.records(id,circle_id,kind,author_id,title,file_path,file_name) values($1,$2,'attachments',$3,'Fictional file',$4,'fictional.png')",[attachmentID,circle,users.survivor,immutablePath]);
  await denied('survivor','update public.records set file_path=$1 where id=$2',[`${circle}/${id(++sequence)}.pdf`,attachmentID]);
  await denied('survivor','update public.records set file_name=$1 where id=$2',['changed.pdf',attachmentID]);
  await rejects('survivor',"insert into public.records(circle_id,kind,author_id,title,severity) values($1,'symptoms',$2,'Invalid rating',6)",[circle,users.survivor]);
  // Storage policies mirror attachment grants and cannot be bypassed by object names.
  const storagePath=`${circle}/${id(++sequence)}.png`;
  await as('caregiver','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional',storagePath,users.caregiver]);
  check((await as('caregiver','select * from storage.objects where name=$1',[storagePath])).rows.length,0,'add-only uploader cannot read files');
  check((await as('survivor','select * from storage.objects where name=$1',[storagePath])).rows.length,1,'survivor can read uploaded object');
  await denied('outsider','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional',storagePath,users.outsider]);
  await denied('caregiver','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional','../other.png',users.caregiver]);
  await denied('caregiver','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional',storagePath,users.survivor]);
  // Positive preconditions for object read/delete and the absence of UPDATE.
  await as('survivor',"update public.circle_permissions set can_read=true,can_delete=false where circle_id=$1 and role='caregiver' and kind='attachments'",[circle]);
  check((await as('caregiver','select * from storage.objects where name=$1',[storagePath])).rows.length,1,'object visible before delete restriction check');
  check((await as('caregiver','delete from storage.objects where name=$1 returning id',[storagePath])).rows.length,0,'file delete denied without delete grant');
  check((await as('caregiver',"update storage.objects set name=$1 where name=$2 returning id",[`${circle}/${id(++sequence)}.png`,storagePath])).rows.length,0,'storage UPDATE denied even when object is readable');
  await as('survivor',"update public.circle_permissions set can_delete=true where circle_id=$1 and role='caregiver' and kind='attachments'",[circle]);
  const deletePath=`${circle}/${id(++sequence)}.png`;
  await as('caregiver','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional',deletePath,users.caregiver]);
  check((await as('caregiver','delete from storage.objects where name=$1 returning id',[deletePath])).rows.length,1,'file deletion works with read+delete');
  await as('caregiver',"insert into public.check_ins(circle_id,sender_id) values($1,$2)",[circle,users.caregiver]);
  await denied('clinician',"insert into public.check_ins(circle_id,sender_id) values($1,$2)",[circle,users.clinician]);
  await denied('caregiver',"insert into public.check_ins(circle_id,sender_id) values($1,$2)",[other,users.caregiver]);
  check((await as('survivor','select * from public.check_ins where circle_id=$1',[circle])).rows.length,1,'survivor receives shared check-in');
  check((await as('clinician','select * from public.check_ins where circle_id=$1',[circle])).rows.length,0,'clinician cannot read check-ins');
  // Symptom-break check-in: caregiver inserts, survivor reads, clinician/outsider cannot.
  // The AFTER INSERT notify trigger must degrade gracefully with no edge endpoint.
  const breakInsert=(await as('caregiver',"insert into public.check_ins(circle_id,sender_id,category,body) values($1,$2,'symptom_break','A caregiver noticed a possible symptom and suggests taking a break.') returning id,category",[circle,users.caregiver])).rows[0];
  check(breakInsert.category,'symptom_break','symptom-break check-in inserts without error despite no live edge endpoint');
  check((await as('survivor',"select * from public.check_ins where circle_id=$1 and category='symptom_break'",[circle])).rows.length,1,'survivor reads the symptom-break check-in');
  check((await as('clinician',"select * from public.check_ins where circle_id=$1 and category='symptom_break'",[circle])).rows.length,0,'clinician cannot read the symptom-break check-in');
  check((await as('outsider',"select * from public.check_ins where circle_id=$1 and category='symptom_break'",[circle])).rows.length,0,'outsider cannot read the symptom-break check-in');
  // The extensions are absent from PGlite. Stand in only for Vault reads and
  // pg_net's queue boundary so the actual trigger and RLS still run in Postgres.
  await db.exec(`
    create schema extensions;
    create extension pgcrypto with schema extensions;
    create schema vault;
    create table vault.decrypted_secrets (name text, decrypted_secret text);
    insert into vault.decrypted_secrets values
      ('steady_project_url', 'https://example.test/'),
      ('steady_symptom_break_webhook_secret', 'fictional-webhook-secret');
    create schema net;
    create table net.test_queue (url text, body jsonb, headers jsonb);
    create function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
                                  headers jsonb default '{}', timeout_milliseconds integer default 1000)
    returns bigint language sql as $$
      insert into net.test_queue values (url, body, headers) returning 1::bigint
    $$;
  `);
  const queuedBreak = (await as('caregiver',
    "insert into public.check_ins(circle_id,sender_id,category,body) values($1,$2,'symptom_break','Take a break.') returning id",
    [circle, users.caregiver])).rows[0];
  await as('caregiver', "insert into public.check_ins(circle_id,sender_id,body) values($1,$2,'General check-in')",
    [circle, users.caregiver]);
  const queue = (await db.query("select * from net.test_queue")).rows;
  const timestamp = queue[0]?.headers['x-steady-webhook-timestamp'];
  assert.match(timestamp, /^\d{10}$/);
  const signature = createHmac('sha256', 'fictional-webhook-secret')
    .update(`${queuedBreak.id}.${timestamp}`).digest('hex');
  check(queue, [{
    url: 'https://example.test/functions/v1/notify-symptom-break',
    body: {check_in_id: queuedBreak.id},
    headers: {'Content-Type': 'application/json', 'x-steady-webhook-timestamp': timestamp,
      'x-steady-webhook-signature': signature}
  }], 'only the symptom-break check-in queues a webhook with the saved check-in ID');
  // device_tokens: a user owns only their own rows; no cross-user access.
  await as('survivor',"insert into public.device_tokens(user_id,token,platform,environment) values($1,'survivor-token-aaaa','ios','sandbox')",[users.survivor]);
  await as('caregiver',"insert into public.device_tokens(user_id,token,platform,environment) values($1,'caregiver-token-bbbb','ios','production')",[users.caregiver]);
  check((await as('survivor','select * from public.device_tokens')).rows.length,1,'user sees only their own device token');
  check((await as('caregiver','select * from public.device_tokens')).rows.length,1,'other user sees only their own device token');
  check((await as('survivor','select * from public.device_tokens where token=$1',['caregiver-token-bbbb'])).rows.length,0,'cross-user device token read denied');
  check((await as('survivor','update public.device_tokens set environment=$1 where user_id=$2 and token=$3 returning token',['production',users.caregiver,'caregiver-token-bbbb'])).rows.length,0,'cross-user device token update affects no rows');
  check((await as('caregiver','delete from public.device_tokens where user_id=$1 and token=$2 returning token',[users.survivor,'survivor-token-aaaa'])).rows.length,0,'cross-user device token delete affects no rows');
  await denied('caregiver',"insert into public.device_tokens(user_id,token) values($1,'spoofed-token-cccc')",[users.survivor]);
  check((await as('survivor','update public.device_tokens set environment=$1 where token=$2 returning environment',['production','survivor-token-aaaa'])).rows[0].environment,'production','user can update their own device token');
  check((await as('survivor','delete from public.device_tokens where token=$1 returning token',['survivor-token-aaaa'])).rows.length,1,'user can delete their own device token');
  // Clinician MRI upload: only works after the survivor grants attachments.add; the
  // survivor and other attachments.read-authorized members can then view it. We set the
  // exact grants we need right here so this does not depend on the permission loop.
  const clinicianUploadPath=`${circle}/${id(++sequence)}.png`, clinicianRecordID=id(++sequence), clinicianRecordPath=`${circle}/${clinicianRecordID}.png`;
  // (1) With the default clinician attachments grant (read=true, add=false) the clinician
  // cannot upload the storage object nor insert the attachments record.
  await as('survivor',"update public.circle_permissions set can_read=true,can_add=false,can_edit=false,can_delete=false where circle_id=$1 and role='clinician' and kind='attachments'",[circle]);
  check((await as('clinician','select private.allowed($1,$2,$3) as allowed',[circle,'attachments','add'])).rows[0].allowed,false,'clinician attachments.add is false by default');
  await denied('clinician','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional',clinicianUploadPath,users.clinician]);
  await denied('clinician',"insert into public.records(id,circle_id,kind,author_id,title,file_path,file_name) values($1,$2,'attachments',$3,'Fictional MRI',$4,'fictional-mri.png')",[clinicianRecordID,circle,users.clinician,clinicianRecordPath]);
  // (2) After the survivor turns on clinician attachments add (and keeps read), the clinician
  // can upload the storage object (owner_id = clinician) and insert the attachments record.
  await as('survivor',"update public.circle_permissions set can_read=true,can_add=true where circle_id=$1 and role='clinician' and kind='attachments'",[circle]);
  check((await as('clinician','select private.allowed($1,$2,$3) as allowed',[circle,'attachments','add'])).rows[0].allowed,true,'survivor-granted clinician attachments.add is true');
  await as('clinician','insert into storage.objects(bucket_id,name,owner_id) values($1,$2,$3)',['steady-fictional',clinicianUploadPath,users.clinician]); assertions++;
  await as('clinician',"insert into public.records(id,circle_id,kind,author_id,title,file_path,file_name) values($1,$2,'attachments',$3,'Fictional MRI illustration',$4,'fictional-mri.png')",[clinicianRecordID,circle,users.clinician,clinicianRecordPath]); assertions++;
  // (3) The survivor (owner) and an attachments.read-authorized caregiver can view the
  // clinician-uploaded record and object; a member WITHOUT attachments.read cannot.
  check((await as('survivor','select * from public.records where id=$1',[clinicianRecordID])).rows.length,1,'survivor reads the clinician-uploaded attachment record');
  check((await as('survivor','select * from storage.objects where name=$1',[clinicianUploadPath])).rows.length,1,'survivor reads the clinician-uploaded storage object');
  await as('survivor',"update public.circle_permissions set can_read=true where circle_id=$1 and role='caregiver' and kind='attachments'",[circle]);
  check((await as('caregiver','select * from public.records where id=$1',[clinicianRecordID])).rows.length,1,'attachments.read caregiver reads the clinician-uploaded record');
  check((await as('caregiver','select * from storage.objects where name=$1',[clinicianUploadPath])).rows.length,1,'attachments.read caregiver reads the clinician-uploaded object');
  await as('survivor',"update public.circle_permissions set can_read=false,can_edit=false,can_delete=false where circle_id=$1 and role='caregiver' and kind='attachments'",[circle]);
  check((await as('caregiver','select * from public.records where id=$1',[clinicianRecordID])).rows.length,0,'member without attachments.read cannot read the clinician-uploaded record');
  check((await as('caregiver','select * from storage.objects where name=$1',[clinicianUploadPath])).rows.length,0,'member without attachments.read cannot read the clinician-uploaded object');
  // (4) The clinician still cannot change grants: only the survivor (owner) may update
  // circle_permissions, so a clinician UPDATE is RLS-filtered to zero rows.
  check((await as('clinician',"update public.circle_permissions set can_add=true where circle_id=$1 and role='caregiver' and kind='attachments' returning role",[circle])).rows.length,0,'clinician cannot change circle grants');
  // Restore caregiver attachments read so the membership-removal checks below still hold.
  await as('survivor',"update public.circle_permissions set can_read=true where circle_id=$1 and role='caregiver' and kind='attachments'",[circle]);
  check((await as('caregiver','select * from storage.objects where name=$1',[storagePath])).rows.length,1,'file visible immediately before membership removal');
  check((await db.query('select revoked_at from public.circle_invitations where token_hash=encode(sha256(convert_to($1,\'UTF8\')),\'hex\')',[spareCaregiverToken])).rows[0].revoked_at,null,'spare invitation is live before removal');
  await db.query("update auth.users set email='caregiver-changed@example.test' where id=$1",[users.caregiver]);
  await as('survivor', profileGrantSQL, [true, circle, users.caregiver]);
  check((await as('caregiver', sharedProfileSQL, [circle])).rows.length, 1, 'profile visible immediately before membership removal');
  await as('survivor','delete from public.circle_members where circle_id=$1 and user_id=$2',[circle,users.caregiver]);
  check((await as('caregiver', sharedProfileSQL, [circle])).rows.length, 0, 'membership removal revokes the shared profile');
  await denied('caregiver','select public.accept_invite($1)',[spareCaregiverToken]);
  check((await db.query('select revoked_at is not null as revoked from public.circle_invitations where token_hash=encode(sha256(convert_to($1,\'UTF8\')),\'hex\')',[spareCaregiverToken])).rows[0].revoked,true,'membership removal atomically revokes spare invitations');
  await denied('caregiver',"insert into public.records(circle_id,kind,author_id,title) values($1,'observations',$2,'Revoked')",[circle,users.caregiver]);
  await denied('caregiver',"insert into public.check_ins(circle_id,sender_id) values($1,$2)",[circle,users.caregiver]);
  check((await as('caregiver','select * from storage.objects where name=$1',[storagePath])).rows.length,0,'membership revocation removes file access');
  const fresh=(await as('survivor','select public.invite_member($1,$2,$3) as token',[circle,'caregiver-changed@example.test','caregiver'])).rows[0].token;
  check((await as('caregiver','select public.accept_invite($1) as id',[fresh])).rows[0].id,circle,'only a new survivor-issued invitation can restore access');
  check((await as('caregiver', sharedProfileSQL, [circle])).rows.length, 0, 'joining again starts with profile sharing off');
  const exposed=(await db.query("select tablename,rowsecurity from pg_tables where schemaname='public' order by tablename")).rows;
  check(exposed.every(table=>table.rowsecurity),true,'RLS enabled on every public table');
  const report={engine:'PGlite 0.5.13 (PostgreSQL WASM)',assertions,permissionCombinations:combinations,status:'PASS',schemaSHA256:createHash('sha256').update(sql.join('\n')).digest('hex'),limitations:['Supabase Auth and Storage service tables are test doubles','No Xcode compile, Swift test execution, hosted service or iPhone run performed']};
  await writeFile(new URL('../Validation/backend-results.json',import.meta.url),JSON.stringify(report,null,2)+'\n');
  console.log(`PASS: ${assertions} assertions; ${combinations} permission combinations, invitations, cross-circle isolation, storage gates, check-ins, symptom-break notification, device tokens, clinician upload with survivor-granted attachments add, and revocation`);
} catch (error) {
  console.error('FAIL:', error.stack, error.code ?? '', error.query ?? '');
  process.exitCode=1;
} finally { await db.close(); }
