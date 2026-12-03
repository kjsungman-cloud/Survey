begin;

alter table survey_private.responses add column if not exists cohort text not null default '1' check (cohort in ('1', '2'));
alter table survey_private.responses drop constraint responses_pkey, add constraint responses_pkey primary key (cohort, browser_id);

create or replace function public.survey_submit(p_answers jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  browser_id text := p_answers->>'deviceId';
  apps text[] := string_to_array(p_answers->>'apps', '|');
  app_count text := p_answers->>'appCount';
  is_paid boolean := p_answers->>'paid' <> '무료만 이용';
  affected integer;
  response_group text := coalesce(p_answers->>'group', '1');
begin
  if jsonb_typeof(p_answers) is distinct from 'object'
     or response_group not in ('1', '2')
     or browser_id is null or browser_id !~ '^[a-z0-9-]{8,80}$'
     or jsonb_typeof(p_answers->'appCount') is distinct from 'number'
     or app_count is null or app_count !~ '^(0|[1-4]?[0-9]|50)$'
     or apps is null or cardinality(apps) = 0
     or not (apps <@ array['ChatGPT', 'Microsoft Copilot', 'Gemini', 'Claude', 'Perplexity', '기타']::text[])
     or cardinality(apps) <> (select count(distinct app) from unnest(apps) as selected(app))
  then
    raise exception 'Invalid response';
  end if;

  if ((p_answers->>'time') is null or (p_answers->>'time') <> all (array['30분 미만', '30분~1시간', '1~2시간', '2시간 이상']::text[])) then
    raise exception 'Invalid response';
  end if;
  if ((p_answers->>'paid') is null or (p_answers->>'paid') <> all (array['무료만 이용', '무료+유료 이용', '유료만 이용']::text[])) then
    raise exception 'Invalid response';
  end if;
  if is_paid and ((p_answers->>'tier') is null or (p_answers->>'tier') <> all (array['개인 기본 유료', '개인 고급 유료', '기업/팀 요금제', '잘 모르겠다']::text[])) then
    raise exception 'Invalid response';
  end if;
  if is_paid and ((p_answers->>'limit') is null or (p_answers->>'limit') <> all (array['없음', '드물게', '가끔', '자주']::text[])) then
    raise exception 'Invalid response';
  end if;
  if is_paid and ((p_answers->>'keep') is null or (p_answers->>'keep') <> all (array['유지', '해지/무료 전환', '잘 모르겠다']::text[])) then
    raise exception 'Invalid response';
  end if;
  if ((p_answers->>'purpose') is null or (p_answers->>'purpose') <> all (array['업무 중심', '업무·비업무 비슷', '비업무 중심']::text[])) then
    raise exception 'Invalid response';
  end if;
  if ((p_answers->>'market') is null or (p_answers->>'market') <> all (array['1개 기업 중심', '2개 기업 중심', '다수 기업 경쟁', '잘 모르겠다']::text[])) then
    raise exception 'Invalid response';
  end if;

  insert into survey_private.responses (cohort, browser_id, answers)
  values (response_group, browser_id, jsonb_build_object(
    'appCount', app_count::integer,
    'time', p_answers->'time',
    'apps', to_jsonb(apps),
    'paid', p_answers->'paid',
    'tier', case when is_paid then p_answers->'tier' end,
    'limit', case when is_paid then p_answers->'limit' end,
    'keep', case when is_paid then p_answers->'keep' end,
    'purpose', p_answers->'purpose',
    'market', p_answers->'market'
  ))
  on conflict on constraint responses_pkey do nothing;

  get diagnostics affected = row_count;
  return jsonb_build_object('ok', true, 'duplicate', affected = 0);
end;
$$;

create or replace function survey_private.survey_results_for(p_group text)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with totals as (
    select count(*) as total,
           count(*) filter (where answers->>'paid' <> '무료만 이용') as paid_total
    from survey_private.responses where cohort = p_group
  ),
  allowed as (
    select field, option
    from (values
      ('time', array['30분 미만', '30분~1시간', '1~2시간', '2시간 이상']::text[]),
      ('apps', array['ChatGPT', 'Microsoft Copilot', 'Gemini', 'Claude', 'Perplexity', '기타']::text[]),
      ('paid', array['무료만 이용', '무료+유료 이용', '유료만 이용']::text[]),
      ('tier', array['개인 기본 유료', '개인 고급 유료', '기업/팀 요금제', '잘 모르겠다']::text[]),
      ('limit', array['없음', '드물게', '가끔', '자주']::text[]),
      ('keep', array['유지', '해지/무료 전환', '잘 모르겠다']::text[]),
      ('purpose', array['업무 중심', '업무·비업무 비슷', '비업무 중심']::text[]),
      ('market', array['1개 기업 중심', '2개 기업 중심', '다수 기업 경쟁', '잘 모르겠다']::text[])
    ) as choices(field, options)
    cross join lateral unnest(options) as choice(option)
  ),
  recorded as (
    select entry.key as field, option
    from survey_private.responses as response
    cross join lateral jsonb_each(response.answers) as entry
    cross join lateral jsonb_array_elements_text(
      case when jsonb_typeof(entry.value) = 'array' then entry.value
           else jsonb_build_array(entry.value) end
    ) as selected(option)
    where response.cohort = p_group and option is not null
  ),
  counts as (
    select field, option, count(*) as n from recorded group by field, option
  ),
  points as (
    select allowed.field, allowed.option, coalesce(counts.n, 0) as n
    from allowed left join counts using (field, option)
    union all
    select field, option || '개', n from counts where field = 'appCount'
  ),
  groups as (
    select field, jsonb_object_agg(option, n) as points
    from points group by field
  )
  select jsonb_build_object('ok', true, 'summary',
    jsonb_build_object('total', total, 'paidTotal', paid_total, 'appCount', '{}'::jsonb)
    || coalesce((select jsonb_object_agg(field, points) from groups), '{}'::jsonb)
  ) from totals;
$$;

revoke all on function survey_private.survey_results_for(text) from public, anon, authenticated;

create or replace function public.survey_results()
returns jsonb language sql stable security definer set search_path = ''
as $$ select survey_private.survey_results_for('1'); $$;

create or replace function public.survey_results_second()
returns jsonb language sql stable security definer set search_path = ''
as $$ select survey_private.survey_results_for('2'); $$;

revoke all on function public.survey_results_second() from public, anon, authenticated;
grant execute on function public.survey_results_second() to anon;

commit;
