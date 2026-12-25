-- Yönetim paneli ve analiz (Oguz, 2026-12-25: "bir projede olması gereken
-- temel yönetim, araç ve analiz sistemleri").
--
-- Kapsam (benchmark: TelemetryDeck ve Aptabase gibi gizlilik öncelikli
-- uygulama analizi, Firebase Crashlytics gibi çökme raporu, Firebase Remote
-- Config gibi uzaktan ayar, App Store 1.2 kuralı için bildir ve gizle):
--   1. Anonim kullanım ölçümü: rastgele cihaz kimliği (hesapla bağlantısız),
--      olay adı ve küçük özellikler. Konum, ad, e-posta, cihaz reklam kimliği yok.
--   2. Çökme ve donma raporları (Apple MetricKit).
--   3. Uygulamadan geri bildirim.
--   4. Paylaşılan gezi için "Bildir" ve yöneticinin gezi gizlemesi.
--   5. Uzaktan ayarlar: ücretli servisleri kapatma düğmeleri ve telefon başı sınırlar.
--   6. Yalnızca yöneticinin (Oguz) okuyabildiği özet fonksiyonları.
--
-- Uygulama tablolara doğrudan yazamaz ve okuyamaz; yalnızca aşağıdaki
-- fonksiyonları çağırır. Fonksiyonlar girdiyi denetler ve boyutu sınırlar.

create schema if not exists private;
revoke all on schema private from public, anon, authenticated;

-- Yöneticiler: e-posta adresi. GitHub Secrets'taki ADMIN_EMAIL'den
-- "Supabase" işi yazar (adres depoya girmez). Panelde aynı adresle,
-- doğrulanmış (Google ya da e-posta bağlantısı) girişle açılır.
create table if not exists private.admins (
    email text primary key check (email = lower(email)),
    added_at timestamptz not null default now()
);

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = '' as $$
    select exists (
        select 1
        from auth.users u
        join private.admins a on a.email = lower(u.email)
        where u.id = auth.uid() and u.email_confirmed_at is not null
    );
$$;

revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

create or replace function private.require_admin() returns void
language plpgsql stable security definer set search_path = '' as $$
begin
    if not public.is_admin() then
        raise exception 'Yalnızca yönetici' using errcode = '42501';
    end if;
end;
$$;

-- Bozuk saat yazısı bütün paketi düşürmesin.
create or replace function private.try_time(value text) returns timestamptz
language plpgsql immutable set search_path = '' as $$
begin
    return value::timestamptz;
exception when others then
    return null;
end;
$$;

-- ---------------------------------------------------------------------------
-- 1. Kullanım olayları

create table if not exists public.events (
    id bigint generated always as identity primary key,
    install_id uuid not null,
    name text not null,
    props jsonb not null default '{}',
    app_version text,
    os_version text,
    lang text,
    created_at timestamptz not null default now()
);

create index if not exists events_created_at on public.events (created_at);
create index if not exists events_name_created on public.events (name, created_at);
create index if not exists events_install_created on public.events (install_id, created_at);
alter table public.events enable row level security;
revoke all on public.events from anon, authenticated;

-- Hangi cihaz hangi gün açık: günlük aktif, yeni kullanıcı ve geri gelme
-- oranı buradan (olaylar 60 günde silinir, bu tablo 400 gün kalır).
create table if not exists private.install_days (
    install_id uuid not null,
    day date not null,
    primary key (install_id, day)
);

create table if not exists private.installs (
    install_id uuid primary key,
    first_seen date not null,
    last_seen date not null,
    app_version text,
    lang text
);

-- Uygulamanın gönderdiği paket: en çok 50 olay. Her olay
-- {"name": "trip_created", "at": "2026-12-25T10:00:00Z", "props": {...}}.
-- Bir cihaz saatte en çok 600 olay yazabilir (kötüye kullanıma karşı).
create or replace function public.track(install_id uuid, app_version text, os_version text, lang text, events jsonb)
returns integer
language plpgsql security definer set search_path = '' as $$
declare
    inserted integer := 0;
    recent integer;
    today date := (now() at time zone 'utc')::date;
begin
    if install_id is null or jsonb_typeof(events) is distinct from 'array' or jsonb_array_length(events) > 50 then
        raise exception 'Geçersiz paket' using errcode = '22023';
    end if;
    select count(*) into recent from public.events e
        where e.install_id = track.install_id and e.created_at > now() - interval '1 hour';
    if recent >= 600 then
        return 0;
    end if;

    insert into public.events (install_id, name, props, app_version, os_version, lang, created_at)
    select track.install_id,
           item->>'name',
           case when jsonb_typeof(item->'props') = 'object' then item->'props' else '{}'::jsonb end,
           left(track.app_version, 20), left(track.os_version, 20), left(track.lang, 8),
           -- Telefonun saati: en çok 7 gün geri, ileri tarih olmaz.
           least(now(), greatest(now() - interval '7 days',
                 coalesce(private.try_time(item->>'at'), now())))
    from jsonb_array_elements(events) item
    where jsonb_typeof(item) = 'object'
      and (item->>'name') ~ '^[a-z][a-z0-9_.]{1,39}$'
      and octet_length(coalesce(item->'props', '{}'::jsonb)::text) <= 2000;
    get diagnostics inserted = row_count;

    if inserted > 0 then
        insert into private.install_days (install_id, day) values (track.install_id, today)
            on conflict do nothing;
        insert into private.installs (install_id, first_seen, last_seen, app_version, lang)
            values (track.install_id, today, today, left(track.app_version, 20), left(track.lang, 8))
            on conflict on constraint installs_pkey do update
            set last_seen = excluded.last_seen, app_version = excluded.app_version, lang = excluded.lang;
    end if;
    return inserted;
end;
$$;

revoke all on function public.track(uuid, text, text, text, jsonb) from public;
grant execute on function public.track(uuid, text, text, text, jsonb) to anon, authenticated;

-- Kullanıcı ölçümü kapatınca telefondaki kimliğe ait her şey silinir.
create or replace function public.forget_install(install_id uuid) returns void
language plpgsql security definer set search_path = '' as $$
begin
    delete from public.events e where e.install_id = forget_install.install_id;
    delete from private.install_days d where d.install_id = forget_install.install_id;
    delete from private.installs i where i.install_id = forget_install.install_id;
end;
$$;

revoke all on function public.forget_install(uuid) from public;
grant execute on function public.forget_install(uuid) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Çökme ve donma raporları (MetricKit; Apple bir gün sonra verir)

create table if not exists public.diagnostics (
    id bigint generated always as identity primary key,
    install_id uuid not null,
    kind text not null check (kind in ('crash', 'hang', 'cpu', 'disk', 'launch')),
    summary text not null default '' check (char_length(summary) <= 300),
    app_version text,
    os_version text,
    device text,
    payload jsonb not null default '{}' check (octet_length(payload::text) <= 65536),
    status text not null default 'new' check (status in ('new', 'done')),
    created_at timestamptz not null default now()
);

create index if not exists diagnostics_created_at on public.diagnostics (created_at desc);
alter table public.diagnostics enable row level security;
revoke all on public.diagnostics from anon, authenticated;

create or replace function public.report_diagnostic(install_id uuid, kind text, summary text, app_version text,
                                                    os_version text, device text, payload jsonb)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if (select count(*) from public.diagnostics d
        where d.install_id = report_diagnostic.install_id and d.created_at > now() - interval '1 day') >= 30 then
        return;
    end if;
    insert into public.diagnostics (install_id, kind, summary, app_version, os_version, device, payload)
    values (install_id, kind, left(coalesce(summary, ''), 300), left(app_version, 20), left(os_version, 20),
            left(device, 40), coalesce(payload, '{}'::jsonb));
end;
$$;

revoke all on function public.report_diagnostic(uuid, text, text, text, text, text, jsonb) from public;
grant execute on function public.report_diagnostic(uuid, text, text, text, text, text, jsonb) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Geri bildirim

create table if not exists public.feedback (
    id bigint generated always as identity primary key,
    install_id uuid,
    user_id uuid default auth.uid() references auth.users (id) on delete set null,
    kind text not null default 'other' check (kind in ('idea', 'bug', 'other')),
    message text not null check (char_length(message) between 1 and 2000),
    app_version text,
    os_version text,
    lang text,
    status text not null default 'new' check (status in ('new', 'done')),
    created_at timestamptz not null default now()
);

create index if not exists feedback_created_at on public.feedback (created_at desc);
alter table public.feedback enable row level security;
revoke all on public.feedback from anon, authenticated;

create or replace function public.send_feedback(install_id uuid, kind text, message text, app_version text,
                                                os_version text, lang text)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if (select count(*) from public.feedback f
        where f.install_id = send_feedback.install_id and f.created_at > now() - interval '1 day') >= 20 then
        raise exception 'Bugün çok fazla geri bildirim gönderildi' using errcode = '54000';
    end if;
    insert into public.feedback (install_id, user_id, kind, message, app_version, os_version, lang)
    values (install_id, auth.uid(), coalesce(kind, 'other'), btrim(message), left(app_version, 20),
            left(os_version, 20), left(lang, 8));
end;
$$;

revoke all on function public.send_feedback(uuid, text, text, text, text, text) from public;
grant execute on function public.send_feedback(uuid, text, text, text, text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Paylaşılan gezide "Bildir" ve yöneticinin gizlemesi (App Store 1.2)

alter table public.shared_trips add column if not exists hidden boolean not null default false;

drop policy if exists "Paylaşılan geziler herkese açık" on public.shared_trips;
create policy "Paylaşılan geziler herkese açık" on public.shared_trips
    for select to anon, authenticated using (not hidden or (select auth.uid()) = owner);

-- Sahibi gizlemeyi kendisi kaldıramaz; yeniden paylaşınca da gizli kalır.
create or replace function private.keep_hidden() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
    if tg_op = 'INSERT' then
        if not public.is_admin() then new.hidden := false; end if;
    elsif new.hidden is distinct from old.hidden and not public.is_admin() then
        new.hidden := old.hidden;
    end if;
    return new;
end;
$$;

drop trigger if exists shared_trips_keep_hidden on public.shared_trips;
create trigger shared_trips_keep_hidden before insert or update on public.shared_trips
    for each row execute function private.keep_hidden();

create table if not exists public.trip_reports (
    id bigint generated always as identity primary key,
    trip_id uuid not null references public.shared_trips (id) on delete cascade,
    reason text not null check (reason in ('spam', 'offensive', 'private', 'other')),
    note text not null default '' check (char_length(note) <= 500),
    install_id uuid,
    reporter uuid default auth.uid() references auth.users (id) on delete set null,
    status text not null default 'new' check (status in ('new', 'done')),
    created_at timestamptz not null default now()
);

create index if not exists trip_reports_created_at on public.trip_reports (created_at desc);
alter table public.trip_reports enable row level security;
revoke all on public.trip_reports from anon, authenticated;

create or replace function public.report_trip(trip_id uuid, reason text, note text, install_id uuid)
returns void
language plpgsql security definer set search_path = '' as $$
begin
    if (select count(*) from public.trip_reports r
        where r.install_id = report_trip.install_id and r.created_at > now() - interval '1 day') >= 20 then
        raise exception 'Bugün çok fazla bildirim gönderildi' using errcode = '54000';
    end if;
    insert into public.trip_reports (trip_id, reason, note, install_id, reporter)
    values (trip_id, reason, left(coalesce(btrim(note), ''), 500), install_id, auth.uid());
end;
$$;

revoke all on function public.report_trip(uuid, text, text, uuid) from public;
grant execute on function public.report_trip(uuid, text, text, uuid) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Uzaktan ayarlar: herkes okur, yalnızca yönetici değiştirir.

create table if not exists public.app_config (
    key text primary key check (key ~ '^[a-z][a-z0-9_]{1,39}$'),
    value jsonb not null,
    note text not null default '',
    updated_at timestamptz not null default now()
);

alter table public.app_config enable row level security;
drop policy if exists "Ayarlar herkese açık" on public.app_config;
create policy "Ayarlar herkese açık" on public.app_config for select to anon, authenticated using (true);
revoke all on public.app_config from anon, authenticated;
grant select on public.app_config to anon, authenticated;

insert into public.app_config (key, value, note) values
    ('google', '{"enabled": true, "nearby_daily": 40}',
     'Google yer bilgisi, arama ve yol tarifi. Kapalıyken harita görünür, Google istekleri gitmez.'),
    ('cloud_voice', '{"enabled": true, "daily_chars": 60000, "monthly_chars": 900000}',
     'Google sesi (Chirp 3 HD). Kapalıyken iPhone sesi okur. Sınırlar telefon başına.'),
    ('geoapify', '{"enabled": true, "daily_credits": 1000}',
     'Geoapify yakındaki yerler ve yürüme süreleri. Sınır telefon başına, günlük.'),
    ('ai', '{"enabled": true}',
     'Gemini ve Groq (fotoğraf ve yazıdan yer bulma, çeviri yedeği).')
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------
-- 6. Günlük özet tablosu ve bakım

create table if not exists private.stats_daily (
    day date not null,
    metric text not null,
    dim text not null default '',
    value bigint not null,
    primary key (day, metric, dim)
);

create or replace function private.rollup(target date) returns void
language plpgsql security definer set search_path = '' as $$
declare
    start timestamptz := target::timestamp at time zone 'utc';
    stop timestamptz := (target + 1)::timestamp at time zone 'utc';
begin
    delete from private.stats_daily where day = target;
    insert into private.stats_daily (day, metric, dim, value)
    select target, 'event', name, count(*) from public.events
        where created_at >= start and created_at < stop group by name
    union all
    select target, 'lang', coalesce(lang, '?'), count(distinct install_id) from public.events
        where created_at >= start and created_at < stop group by 2, 3
    union all
    select target, 'version', coalesce(app_version, '?'), count(distinct install_id) from public.events
        where created_at >= start and created_at < stop group by 2, 3
    union all
    select target, 'city', left(props->>'city', 60), count(*) from public.events
        where created_at >= start and created_at < stop and coalesce(props->>'city', '') <> '' group by 2, 3
    union all
    select target, 'error', left(coalesce(props->>'service', '?') || ' ' || coalesce(props->>'code', ''), 60), count(*)
        from public.events where created_at >= start and created_at < stop and name = 'error' group by 2, 3
    union all
    -- "usage" olayı: {"google.details": 12, "voice.chars": 3400, ...} (telefonun bir günlük sayaçları)
    select target, 'usage', u.key, sum(case when jsonb_typeof(u.value) = 'number' then (u.value)::text::numeric else 0 end)::bigint
        from public.events e, jsonb_each(e.props) u
        where e.created_at >= start and e.created_at < stop and e.name = 'usage' and u.key ~ '^[a-z0-9_.]{1,40}$'
        group by u.key;
end;
$$;

-- GitHub'daki "Yönetim bakımı" işi her gün çağırır (aynı zamanda Supabase'in
-- ücretsiz projesi 7 gün hareketsiz kalınca durmasın diye).
create or replace function private.daily_maintenance() returns text
language plpgsql security definer set search_path = '' as $$
declare
    d date;
    today date := (now() at time zone 'utc')::date;
begin
    -- Son 3 günün özeti (geç gelen olaylar için yeniden).
    for d in select generate_series((today - 3)::timestamp, today::timestamp, interval '1 day')::date loop
        perform private.rollup(d);
    end loop;
    delete from public.events where created_at < now() - interval '60 days';
    delete from public.diagnostics where created_at < now() - interval '90 days';
    delete from private.install_days where day < today - 400;
    return format('olay: %s, cihaz: %s, veritabanı: %s',
                  (select count(*) from public.events), (select count(*) from private.installs),
                  pg_size_pretty(pg_database_size(current_database())));
end;
$$;

-- Günlük bakım Supabase'in içinde (pg_cron, ücretsiz planda var): GitHub
-- Actions dakikası harcamaz. pg_cron açılamazsa kurulum durmaz; panel her
-- açılışta bugünün ve dünün özetini zaten yeniden çıkarır.
do $cron$
begin
    create extension if not exists pg_cron;
    perform cron.unschedule(jobid) from cron.job where jobname = 'travelapp-daily';
    perform cron.schedule('travelapp-daily', '17 3 * * *', 'select private.daily_maintenance()');
exception when others then
    raise notice 'pg_cron kullanılamadı: %', sqlerrm;
end;
$cron$;

-- ---------------------------------------------------------------------------
-- 7. Yönetim paneli fonksiyonları (yalnızca yönetici)

create or replace function public.admin_dashboard(days integer default 30) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
    today date := (now() at time zone 'utc')::date;
    span integer := least(greatest(coalesce(days, 30), 7), 365);
    since date;
    result jsonb;
begin
    perform private.require_admin();
    since := today - span + 1;
    -- Bugünün ve dünün özeti taze olsun.
    perform private.rollup(today - 1);
    perform private.rollup(today);

    select jsonb_build_object(
        'generated_at', now(),
        'days', span,
        'db_bytes', pg_database_size(current_database()),
        'kpis', jsonb_build_object(
            'active_today', (select count(*) from private.install_days where day = today),
            'active_7', (select count(distinct install_id) from private.install_days where day > today - 7),
            'active_30', (select count(distinct install_id) from private.install_days where day > today - 30),
            'new_7', (select count(*) from private.installs where first_seen > today - 7),
            'installs', (select count(*) from private.installs),
            'profiles', (select count(*) from public.profiles),
            'shared_trips', (select count(*) from public.shared_trips where not hidden),
            'hidden_trips', (select count(*) from public.shared_trips where hidden),
            'feedback_new', (select count(*) from public.feedback where status = 'new'),
            'reports_new', (select count(*) from public.trip_reports where status = 'new'),
            'crashes_7', (select count(*) from public.diagnostics where kind = 'crash' and created_at > now() - interval '7 days')
        ),
        'daily', (select coalesce(jsonb_agg(jsonb_build_object(
                        'day', g.day,
                        'active', (select count(*) from private.install_days d where d.day = g.day),
                        'new', (select count(*) from private.installs i where i.first_seen = g.day)
                    ) order by g.day), '[]')
                  from (select generate_series(since::timestamp, today::timestamp, interval '1 day')::date as day) g),
        'retention', (
            -- Son 60 günde ilk kez gelen cihazların kaçı 1., 7. ve 30. gün yeniden açtı.
            select jsonb_build_object(
                'd1', round(100.0 * count(*) filter (where exists (select 1 from private.install_days x where x.install_id = i.install_id and x.day = i.first_seen + 1))
                            / nullif(count(*) filter (where i.first_seen <= today - 1), 0)),
                'd7', round(100.0 * count(*) filter (where exists (select 1 from private.install_days x where x.install_id = i.install_id and x.day between i.first_seen + 7 and i.first_seen + 13))
                            / nullif(count(*) filter (where i.first_seen <= today - 13), 0)),
                'd30', round(100.0 * count(*) filter (where exists (select 1 from private.install_days x where x.install_id = i.install_id and x.day between i.first_seen + 30 and i.first_seen + 44))
                             / nullif(count(*) filter (where i.first_seen <= today - 44), 0)),
                'cohort', count(*))
            from private.installs i where i.first_seen > today - 60),
        'events', private.top('event', since, today, 40),
        'cities', private.top('city', since, today, 15),
        'errors', private.top('error', since, today, 20),
        'langs', (select coalesce(jsonb_agg(jsonb_build_object('dim', coalesce(lang, '?'), 'value', n) order by n desc), '[]')
                  from (select lang, count(*) n from private.installs where last_seen > today - 30 group by lang) l),
        'versions', (select coalesce(jsonb_agg(jsonb_build_object('dim', coalesce(app_version, '?'), 'value', n) order by n desc), '[]')
                     from (select app_version, count(*) n from private.installs where last_seen > today - 30 group by app_version) v),
        'usage_today', private.top('usage', today, today, 50),
        'usage_month', private.top('usage', date_trunc('month', today)::date, today, 50),
        'usage_daily', (select coalesce(jsonb_agg(jsonb_build_object('day', day, 'dim', dim, 'value', value) order by day), '[]')
                        from private.stats_daily where metric = 'usage' and day >= since)
    ) into result;
    return result;
end;
$$;

create or replace function private.top(metric text, since date, until date, size integer) returns jsonb
language sql stable security definer set search_path = '' as $$
    select coalesce(jsonb_agg(jsonb_build_object('dim', dim, 'value', total) order by total desc), '[]')
    from (select dim, sum(value)::bigint as total from private.stats_daily s
          where s.metric = top.metric and s.day between since and until
          group by dim order by total desc limit size) t;
$$;

-- Liste: 'feedback', 'reports', 'diagnostics', 'trips'.
create or replace function public.admin_list(kind text, search text default '', size integer default 100)
returns jsonb
language plpgsql security definer set search_path = '' as $$
#variable_conflict use_column
declare
    result jsonb;
    limit_rows integer := least(greatest(coalesce(size, 100), 1), 500);
    pattern text := '%' || coalesce(search, '') || '%';
begin
    perform private.require_admin();
    if kind = 'feedback' then
        select coalesce(jsonb_agg(to_jsonb(f) order by f.created_at desc), '[]') into result
        from (select id, kind, message, app_version, os_version, lang, status, created_at,
                     (user_id is not null) as signed_in
              from public.feedback where message ilike pattern order by created_at desc limit limit_rows) f;
    elsif kind = 'reports' then
        select coalesce(jsonb_agg(to_jsonb(r) order by r.created_at desc), '[]') into result
        from (select r.id, r.trip_id, r.reason, r.note, r.status, r.created_at, t.title, t.hidden,
                     p.name as owner_name
              from public.trip_reports r
              join public.shared_trips t on t.id = r.trip_id
              left join public.profiles p on p.id = t.owner
              order by r.created_at desc limit limit_rows) r;
    elsif kind = 'diagnostics' then
        select coalesce(jsonb_agg(to_jsonb(d) order by d.created_at desc), '[]') into result
        from (select id, kind, summary, app_version, os_version, device, status, created_at, payload
              from public.diagnostics where summary ilike pattern order by created_at desc limit limit_rows) d;
    elsif kind = 'trips' then
        select coalesce(jsonb_agg(to_jsonb(t) order by t.updated_at desc), '[]') into result
        from (select t.id, t.title, t.cities, t.days, t.place_count, t.hidden, t.created_at, t.updated_at,
                     p.name as owner_name, p.emoji as owner_emoji,
                     (select count(*) from public.trip_reports r where r.trip_id = t.id) as reports
              from public.shared_trips t left join public.profiles p on p.id = t.owner
              where t.title ilike pattern or array_to_string(t.cities, ' ') ilike pattern
              order by t.updated_at desc limit limit_rows) t;
    else
        raise exception 'Bilinmeyen liste: %', kind using errcode = '22023';
    end if;
    return result;
end;
$$;

-- Durum değiştir: feedback/reports/diagnostics → 'new' ya da 'done'.
create or replace function public.admin_set_status(kind text, id bigint, status text) returns void
language plpgsql security definer set search_path = '' as $$
begin
    perform private.require_admin();
    if status not in ('new', 'done') then raise exception 'Geçersiz durum' using errcode = '22023'; end if;
    if kind = 'feedback' then
        update public.feedback f set status = admin_set_status.status where f.id = admin_set_status.id;
    elsif kind = 'reports' then
        update public.trip_reports r set status = admin_set_status.status where r.id = admin_set_status.id;
    elsif kind = 'diagnostics' then
        update public.diagnostics d set status = admin_set_status.status where d.id = admin_set_status.id;
    else
        raise exception 'Bilinmeyen liste: %', kind using errcode = '22023';
    end if;
end;
$$;

create or replace function public.admin_hide_trip(trip_id uuid, hidden boolean) returns void
language plpgsql security definer set search_path = '' as $$
begin
    perform private.require_admin();
    update public.shared_trips t set hidden = admin_hide_trip.hidden where t.id = trip_id;
    if hidden then
        update public.trip_reports r set status = 'done' where r.trip_id = admin_hide_trip.trip_id;
    end if;
end;
$$;

create or replace function public.admin_set_config(key text, value jsonb) returns void
language plpgsql security definer set search_path = '' as $$
begin
    perform private.require_admin();
    if jsonb_typeof(value) is distinct from 'object' or octet_length(value::text) > 4000 then
        raise exception 'Geçersiz ayar' using errcode = '22023';
    end if;
    update public.app_config c set value = admin_set_config.value, updated_at = now() where c.key = admin_set_config.key;
    if not found then raise exception 'Bilinmeyen ayar: %', key using errcode = '22023'; end if;
end;
$$;

do $$
declare
    fn text;
begin
    foreach fn in array array[
        'public.admin_dashboard(integer)',
        'public.admin_list(text, text, integer)',
        'public.admin_set_status(text, bigint, text)',
        'public.admin_hide_trip(uuid, boolean)',
        'public.admin_set_config(text, jsonb)'
    ] loop
        execute format('revoke all on function %s from public, anon', fn);
        execute format('grant execute on function %s to authenticated', fn);
    end loop;
end;
$$;

revoke all on all functions in schema private from public, anon, authenticated;
