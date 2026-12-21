-- ============================================================================
-- בדיקת מסמך מהטאבלט מול השרת. קריאה בלבד: לא יוצר ולא כותב כלום.
-- אפשר להריץ כבר עכשיו, לפני שאושרה סכמת crosswalk.
-- משנים רק את בלוק params למטה.
--
-- ההצלבה היא לפי מספרים (מספר מסמך, תאריך, מספר שורות, כמות, סכום),
-- לא לפי שם סוג המסמך. השם רק מוצג כדי לראות אם הוא "שם אחר".
-- ============================================================================
with params as (
  select
    '747506'::text      as doc_number,   -- מספר המסמך בטאבלט
    74::int             as tablet_type,  -- 11 הזמנה | 74 החזרה על תנאי | 170 הזמנה נוספת | 174 ה. מחיר
    date '2026-12-20'   as doc_date,     -- תאריך בטאבלט
    1::int              as line_count,   -- מספר שורות בטאבלט (null אם לא ידוע)
    null::numeric       as amount        -- סכום בטאבלט (null אם לא ידוע)
),
tablet_type_name as (
  select case tablet_type when 11 then 'הזמנה' when 74 then 'החזרה על תנאי'
                          when 170 then 'הזמנה נוספת' when 174 then 'ה. מחיר' end as name
  from params
),
-- כל המקומות בשרת שבהם מסמך יכול להופיע, בצורה אחידה
server_docs as (
  select 'moryam_data.orders' src, document_number doc, document_type dtype, document_date ddate,
         count(*) lines, sum(abs(quantity)) qty, sum(abs(quantity*net_unit_price)) amount
  from moryam_data.orders, params p
  where document_number in (p.doc_number, '100'||p.doc_number)
  group by 1,2,3,4
  union all
  select 'moryam_data.returns', document_reference, document_type, document_date,
         count(*), sum(abs(quantity)), null
  from moryam_data.returns, params p
  where document_reference in (p.doc_number, '100'||p.doc_number)
  group by 1,2,3,4
  union all
  select 'moryam_data.billing_delivery_history', document_reference, document_type, document_date,
         count(*), sum(abs(reported_quantity)), sum(abs(reported_amount))
  from moryam_data.billing_delivery_history, params p
  where document_reference in (p.doc_number, '100'||p.doc_number)
  group by 1,2,3,4
  union all
  select 'moryam_data.credits', document_reference, document_type, document_date,
         count(*), sum(abs(quantity)), max(document_total_before_vat_once)
  from moryam_data.credits, params p
  where document_reference = p.doc_number
  group by 1,2,3,4
  union all
  select 'moryam_data.invoices', document_reference, document_type, document_date,
         count(*), sum(abs(quantity)), max(document_total_before_vat_once)
  from moryam_data.invoices, params p
  where document_reference = p.doc_number
  group by 1,2,3,4
  union all
  -- קישור רשמי: מספר הטאבלט -> שורת אפליקציה -> הזמנת סוכן הרשומה בחשבשבת (100xxxxxx)
  select 'hashavshevet.order626_tablet_reference -> orders', o.document_number, o.document_type, o.document_date,
         count(*), sum(abs(o.quantity)), sum(abs(o.quantity*o.net_unit_price))
  from hashavshevet.order626_tablet_reference t
  join moryam_data.orders o on o.app_line_id = t.app_line_id, params p
  where t.tablet_reference = p.doc_number
  group by 1,2,3,4
),
scored as (
  select s.*,
    case when s.doc = p.doc_number then 'אותו מספר'
         else 'מספר אחר (' || s.doc || ')' end                         as number_match,
    s.ddate - p.doc_date                                               as days_diff,
    s.lines - p.line_count                                             as lines_diff,
    case when p.amount is null or s.amount is null then null
         else round(100*(s.amount - p.amount)/nullif(p.amount,0),1) end as amount_diff_pct,
    (s.doc = p.doc_number and s.dtype = (select name from tablet_type_name)) as same_name
  from server_docs s, params p
)
select
  case
    when count(*) over () = 0 then null
    when bool_or(same_name) over () then 'נמצא בשרת'
    else 'נמצא בשם אחר'
  end as verdict,
  src as server_table, doc as server_doc, dtype as server_type_name,
  (select name from tablet_type_name) as tablet_type_name,
  number_match, ddate as server_date, days_diff, lines, lines_diff, qty, round(amount,2) amount, amount_diff_pct
from scored
union all
-- אם לא נמצא כלום: "חסר", ומבחינים בין "עוד לא נרשם" לבין "באמת חסר"
select
  case when p.doc_date >= current_date - 4
       then 'לא נמצא. כנראה עוד בטיפול ולא נרשם בחשבשבת (המסמך מ-' || (current_date - p.doc_date) || ' ימים אחרונים)'
       else 'באמת חסר' end,
  null, p.doc_number, null, (select name from tablet_type_name), null, null, null, null, null, null, null, null
from params p
where not exists (select 1 from server_docs)
order by server_table nulls last, server_doc;
