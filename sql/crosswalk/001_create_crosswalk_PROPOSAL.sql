-- ============================================================================
-- הצעה בלבד. לא הורץ בשרת. מחכה לאישור של דוד.
-- יוצר סכמה נפרדת בשם crosswalk. לא נוגע ב-hashavshevet ולא ב-moryam_data, רק קורא מהן.
--
-- מה ייווצר:
--   1. סכמה crosswalk
--   2. טבלה crosswalk.name_map: ספר ההצלבות המאושר (5 השורות של 21.12)
--   3. טבלה crosswalk.match_suggestions: הצעות שמחכות לאישור. שום דבר לא עובר לספר בלי אישור
--   4. פונקציה crosswalk.check_document(...): מקבלת מסמך מהטאבלט ומחזירה
--      "נמצא בשרת" / "נמצא בשם אחר" / "לא נמצא, כנראה בטיפול" / "באמת חסר".
--      אם נמצא בשם אחר שלא בספר, נרשמת הצעה בסטטוס "ממתין לאישור"
--   5. פונקציה crosswalk.approve_suggestion(id, approver): מעבירה הצעה לספר. רק דוד קורא לה
-- ============================================================================

create schema if not exists crosswalk;
comment on schema crosswalk is 'ספר ההצלבות: אותו דבר בשמות שונים במערכות שונות. התאמה חדשה רק אחרי אישור ידני.';

-- 2. ספר ההצלבות המאושר
create table crosswalk.name_map (
  id              bigint generated always as identity primary key,
  source_system   text not null,          -- למשל 'מוביליטי'
  source_type_code int,                   -- 11 / 74 / 170 / 174
  source_name     text not null,          -- 'החזרה על תנאי'
  target_system   text not null default 'moryam-data',
  target_objects  text not null,          -- 'moryam_data.returns, moryam_data.billing_delivery_history'
  target_name     text,                   -- 'החזרה סוכן'
  number_rule     text not null,          -- 'same' / 'prefix_100' / 'tablet_reference_link' / 'none'
  match_rule      text not null,          -- הסבר במילים
  evidence        text,
  verified_on     date,
  approved_by     text,                   -- מי אישר
  approved_at     timestamptz default now(),
  status          text not null default 'מאושר' check (status in ('מאושר','פתוח','אין מקבילה'))
);

-- 3. הצעות שמחכות לאישור
create table crosswalk.match_suggestions (
  id              bigint generated always as identity primary key,
  created_at      timestamptz not null default now(),
  tablet_doc      text not null,
  tablet_type_code int,
  tablet_date     date,
  tablet_lines    int,
  tablet_amount   numeric,
  server_object   text not null,
  server_doc      text not null,
  server_type_name text,
  server_date     date,
  server_lines    int,
  server_amount   numeric,
  why             text,                   -- על מה ההצעה מבוססת (מספרים)
  status          text not null default 'ממתין לאישור'
                  check (status in ('ממתין לאישור','אושר','נדחה')),
  decided_by      text,
  decided_at      timestamptz,
  unique (tablet_doc, server_object, server_doc)
);

-- 5 הממצאים של 21.12.2026
insert into crosswalk.name_map
  (source_system, source_type_code, source_name, target_objects, target_name, number_rule, match_rule, evidence, verified_on, approved_by, status)
values
  ('מוביליטי', 74, 'החזרה על תנאי', 'moryam_data.billing_delivery_history, moryam_data.returns', 'החזרה סוכן',
   'same', 'אותו מספר מסמך (747xxx), אותו תאריך, אותו מספר שורות',
   '747507=2, 747506=1, 747505=2, 747502=8 שורות, 20.12', '2026-12-21', 'דוד', 'מאושר'),
  ('מוביליטי', 11, 'הזמנה', 'moryam_data.orders', 'הזמנת סוכן',
   'tablet_reference_link', 'מקור 289xxx + רשום 100289xxx. קישור: order626_tablet_reference -> app_line_id -> orders. הרשום מגיע אחרי 3-4 ימים, לפעמים עם פחות שורות',
   '289404: 23/22 שורות; 289419: 48/45; 289400: 6/6', '2026-12-21', 'דוד', 'מאושר'),
  ('מוביליטי', 170, 'הזמנה נוספת', 'טרם נבדק', null, 'none', 'טרם נבדק', null, null, null, 'פתוח'),
  ('מוביליטי', 174, 'ה. מחיר', 'טרם נבדק', null, 'none', 'טרם נבדק', null, null, null, 'פתוח'),
  ('מוביליטי', null, 'אסמכתא 17 ספרות', 'אין', null, 'none',
   'אין מקבילה בשרת. יש רק tablet_reference בן 6 ספרות או 0', '5,018 שורות 0; 3,596 שורות 289xxx; 260 שורות 714xxx', '2026-12-21', 'דוד', 'אין מקבילה'),
  ('מוביליטי', null, 'שורה בטיפול', 'עוד לא בשרת', null, 'none',
   'נכנס לשרת רק אחרי רישום בחשבשבת', '289475-289476 הגיעו ב-21.12; 289473-289474 עדיין לא', '2026-12-21', 'דוד', 'מאושר');

-- 4. בדיקת מסמך
create or replace function crosswalk.check_document(
  p_doc         text,
  p_type_code   int     default null,   -- 11 / 74 / 170 / 174
  p_date        date    default null,
  p_lines       int     default null,
  p_amount      numeric default null,
  p_log_suggestion boolean default true
)
returns table (
  verdict text, server_object text, server_doc text, server_type_name text,
  server_date date, days_diff int, lines bigint, lines_diff bigint,
  qty numeric, amount numeric, amount_diff_pct numeric, in_book boolean
)
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_tablet_name text := case p_type_code when 11 then 'הזמנה' when 74 then 'החזרה על תנאי'
                                         when 170 then 'הזמנה נוספת' when 174 then 'ה. מחיר' end;
  v_book_name text;
  v_found boolean;
begin
  select m.target_name into v_book_name
  from crosswalk.name_map m
  where m.source_type_code = p_type_code and m.status = 'מאושר'
  limit 1;

  create temp table if not exists _cw_hits (
    server_object text, server_doc text, server_type_name text, server_date date,
    lines bigint, qty numeric, amount numeric) on commit drop;
  truncate _cw_hits;

  insert into _cw_hits
  select 'moryam_data.orders', o.document_number, o.document_type, o.document_date,
         count(*), sum(abs(o.quantity)), sum(abs(o.quantity*o.net_unit_price))
  from moryam_data.orders o where o.document_number in (p_doc, '100'||p_doc) group by 1,2,3,4
  union all
  select 'moryam_data.returns', r.document_reference, r.document_type, r.document_date,
         count(*), sum(abs(r.quantity)), null
  from moryam_data.returns r where r.document_reference in (p_doc, '100'||p_doc) group by 1,2,3,4
  union all
  select 'moryam_data.billing_delivery_history', b.document_reference, b.document_type, b.document_date,
         count(*), sum(abs(b.reported_quantity)), sum(abs(b.reported_amount))
  from moryam_data.billing_delivery_history b where b.document_reference in (p_doc, '100'||p_doc) group by 1,2,3,4
  union all
  select 'moryam_data.credits', c.document_reference, c.document_type, c.document_date,
         count(*), sum(abs(c.quantity)), max(c.document_total_before_vat_once)
  from moryam_data.credits c where c.document_reference = p_doc group by 1,2,3,4
  union all
  select 'moryam_data.invoices', i.document_reference, i.document_type, i.document_date,
         count(*), sum(abs(i.quantity)), max(i.document_total_before_vat_once)
  from moryam_data.invoices i where i.document_reference = p_doc group by 1,2,3,4
  union all
  select 'order626_tablet_reference -> orders', o.document_number, o.document_type, o.document_date,
         count(*), sum(abs(o.quantity)), sum(abs(o.quantity*o.net_unit_price))
  from hashavshevet.order626_tablet_reference t
  join moryam_data.orders o on o.app_line_id = t.app_line_id
  where t.tablet_reference = p_doc group by 1,2,3,4;

  select exists(select 1 from _cw_hits) into v_found;

  if not v_found then
    return query select
      case when p_date is not null and p_date >= current_date - 4
           then 'לא נמצא. כנראה עוד בטיפול ולא נרשם בחשבשבת'
           else 'באמת חסר' end,
      null::text, p_doc, null::text, null::date, null::int, null::bigint, null::bigint,
      null::numeric, null::numeric, null::numeric, false;
    return;
  end if;

  -- הצעה לאישור: נמצא בשם או במספר שלא מכוסים בספר
  if p_log_suggestion then
    insert into crosswalk.match_suggestions
      (tablet_doc, tablet_type_code, tablet_date, tablet_lines, tablet_amount,
       server_object, server_doc, server_type_name, server_date, server_lines, server_amount, why)
    select p_doc, p_type_code, p_date, p_lines, p_amount,
           h.server_object, h.server_doc, h.server_type_name, h.server_date, h.lines, h.amount,
           'מספר ' || case when h.server_doc = p_doc then 'זהה' else 'שונה' end
           || '; הפרש ימים ' || coalesce((h.server_date - p_date)::text, '?')
           || '; הפרש שורות ' || coalesce((h.lines - p_lines)::text, '?')
    from _cw_hits h
    where h.server_type_name is distinct from v_tablet_name
      and h.server_type_name is distinct from v_book_name
    on conflict do nothing;
  end if;

  return query
  select
    case when h.server_doc = p_doc and (h.server_type_name = v_tablet_name or h.server_type_name = v_book_name)
         then 'נמצא בשרת' else 'נמצא בשם אחר' end,
    h.server_object, h.server_doc, h.server_type_name, h.server_date,
    (h.server_date - p_date)::int, h.lines, h.lines - p_lines, h.qty, round(h.amount, 2),
    case when p_amount is null or h.amount is null then null
         else round(100*(h.amount - p_amount)/nullif(p_amount, 0), 1) end,
    (h.server_type_name = v_book_name)
  from _cw_hits h
  order by h.server_object, h.server_doc;
end $$;

comment on function crosswalk.check_document is
  'בודק מסמך מהטאבלט מול השרת לפי מספר, תאריך, שורות וסכום. התאמה שלא בספר נרשמת כהצעה שממתינה לאישור.';

-- 5. אישור הצעה (רק ידני, רק דוד)
create or replace function crosswalk.approve_suggestion(p_id bigint, p_approver text, p_approve boolean default true)
returns text
language plpgsql
security invoker
set search_path = ''
as $$
declare s crosswalk.match_suggestions;
begin
  select * into s from crosswalk.match_suggestions where id = p_id and status = 'ממתין לאישור';
  if not found then return 'אין הצעה ממתינה במספר הזה'; end if;

  update crosswalk.match_suggestions
     set status = case when p_approve then 'אושר' else 'נדחה' end,
         decided_by = p_approver, decided_at = now()
   where id = p_id;

  if p_approve then
    insert into crosswalk.name_map
      (source_system, source_type_code, source_name, target_objects, target_name,
       number_rule, match_rule, evidence, verified_on, approved_by)
    values ('מוביליטי', s.tablet_type_code,
            case s.tablet_type_code when 11 then 'הזמנה' when 74 then 'החזרה על תנאי'
                                    when 170 then 'הזמנה נוספת' when 174 then 'ה. מחיר' else 'לא ידוע' end,
            s.server_object, s.server_type_name,
            case when s.server_doc = s.tablet_doc then 'same' else 'other_number' end,
            s.why, 'מסמך ' || s.tablet_doc || ' -> ' || s.server_doc, current_date, p_approver);
  end if;
  return case when p_approve then 'אושר ונכנס לספר' else 'נדחה' end;
end $$;

-- הרשאות: אף אחד מבחוץ (anon / authenticated) לא ניגש לסכמה. רק אנחנו דרך הניהול.
revoke all on schema crosswalk from public, anon, authenticated;
