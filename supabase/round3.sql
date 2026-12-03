begin;

create schema if not exists survey_private;
revoke all on schema survey_private from public, anon, authenticated;

create table if not exists survey_private.round3_responses (
  browser_id text primary key,
  submitted_at timestamptz not null default now(),
  answers jsonb not null
);
alter table survey_private.round3_responses enable row level security;
revoke all on survey_private.round3_responses from public, anon, authenticated;

create or replace function public.survey_round3_submit(p_browser_id text, p_answers jsonb)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare
  allowed constant jsonb := $options${"time":["최근 4주간 사용하지 않음","30분 미만","30분 이상~1시간 미만","1시간 이상~2시간 미만","2시간 이상~3시간 미만","3시간 이상"],"purpose":["업무 중심","업무·비업무 비슷","비업무 중심","해당 없음"],"paid":["무료만 이용","무료+유료 이용","유료만 이용","미사용"],"daysNow":["0일","1일","2일","3일","4일","5일","6일","7일"],"daysFuture":["0일","1일","2일","3일","4일","5일","6일","7일"],"dependence":["다른 AI 앱으로 비슷하게 처리","다른 AI 앱을 써도 시간이 더 들거나 품질이 떨어짐","AI 없이 처리하되 시간이 더 들거나 품질이 떨어짐","일부 일을 미루거나 중단","해당 없음"],"spendNow":["0원","0원 초과~1만원 미만","1만~3만원 미만","3만~6만원 미만","6만~10만원 미만","10만원 이상","모름"],"spendFuture":["0원","0원 초과~1만원 미만","1만~3만원 미만","3만~6만원 미만","6만~10만원 미만","10만원 이상","모름"],"payer":["본인 직접 결제","회사·학교가 별도 구매","회사·학교의 기존 소프트웨어 계약에 포함","다른 개인 구독에 포함","무료","모름","해당 없음"],"appNow":["ChatGPT","Microsoft Copilot","Gemini","Claude","Perplexity","기타","미사용","모름"],"appFuture":["ChatGPT","Microsoft Copilot","Gemini","Claude","Perplexity","기타","미사용","모름"],"market":["1개 기업 중심","2개 기업 중심","다수 기업 경쟁","잘 모르겠다"],"keep":["유지","더 저렴한 유료 서비스로 변경","해지·무료 전환","잘 모르겠다"],"leader1":["OpenAI","Microsoft","Google","Anthropic","Perplexity","기타","모름"],"leader2":["OpenAI","Microsoft","Google","Anthropic","Perplexity","기타","모름"]}$options$::jsonb;
  clean jsonb := '{}'::jsonb;
  market text := p_answers->>'market';
  paid text := p_answers->>'paid';
  item record;
  answer text;
  affected integer;
begin
  if p_browser_id is null or p_browser_id !~ '^[a-z0-9-]{8,80}$'
     or jsonb_typeof(p_answers) is distinct from 'object' then
    raise exception 'Invalid response';
  end if;

  for item in select key, value from jsonb_each(allowed) loop
    if (item.key = 'keep' and paid not in ('무료+유료 이용', '유료만 이용'))
       or (item.key = 'leader1' and market not in ('1개 기업 중심', '2개 기업 중심'))
       or (item.key = 'leader2' and market <> '2개 기업 중심') then
      continue;
    end if;

    answer := p_answers->>item.key;
    if jsonb_typeof(p_answers->item.key) is distinct from 'string'
       or not (item.value ? answer) then
      raise exception 'Invalid response';
    end if;
    clean := clean || jsonb_build_object(item.key, answer);
  end loop;

  if clean->>'leader1' = clean->>'leader2' and clean->>'leader2' not in ('기타', '모름') then
    raise exception 'Choose two distinct companies';
  end if;

  insert into survey_private.round3_responses (browser_id, answers)
  values (p_browser_id, clean)
  on conflict (browser_id) do nothing;
  get diagnostics affected = row_count;

  return jsonb_build_object('ok', true, 'duplicate', affected = 0);
end;
$$;

create or replace function public.survey_round3_results()
returns jsonb language sql stable security definer set search_path = ''
as $$
  with counts as (
    select entry.key as field, entry.value as answer, count(*) as n
    from survey_private.round3_responses as response
    cross join lateral jsonb_each_text(response.answers) as entry
    group by entry.key, entry.value
  ), groups as (
    select field, jsonb_object_agg(answer, n) as counts
    from counts group by field
  )
  select jsonb_build_object(
    'ok', true,
    'total', (select count(*) from survey_private.round3_responses),
    'counts', coalesce((select jsonb_object_agg(field, counts) from groups), '{}'::jsonb)
  );
$$;

revoke all on function public.survey_round3_submit(text, jsonb), public.survey_round3_results() from public, anon, authenticated;
grant execute on function public.survey_round3_submit(text, jsonb), public.survey_round3_results() to anon;

commit;
