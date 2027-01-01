use crate::ledger::{Entry, Ledger};
use crate::names::{owner, session, Names};
use crate::Tokens;
use chrono::{DateTime, Days, NaiveDate, TimeZone};
use serde::Serialize;
use std::collections::{BTreeMap, HashMap};

pub const UNKNOWN: &str = "?";
/// The longest range the chart can show.
pub const CHART_DAYS: u64 = 120;
/// Calendar days including today, or everything.
pub(crate) const PERIODS: [(&str, Option<u64>); 4] = [("today", Some(1)), ("week", Some(7)), ("month", Some(30)), ("all", None)];

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Account { pub tokens: Tokens, pub models: BTreeMap<String, Tokens> }

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Day { pub day: NaiveDate, pub account: String, pub tokens: Tokens }

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
pub struct Summary {
    /// Period, then account.
    pub periods: BTreeMap<String, BTreeMap<String, Account>>,
    pub days: Vec<Day>,
}

/// The first of this many days, including today.
pub(crate) fn first_day(today: NaiveDate, days: u64) -> NaiveDate { today.checked_sub_days(Days::new(days - 1)).unwrap_or(today) }

/// The first moment of a day. Where midnight is skipped by a clock change, the day starts later.
fn start<Tz: TimeZone>(day: NaiveDate, zone: &Tz) -> i64 {
    (0..4).find_map(|hour| zone.from_local_datetime(&day.and_hms_opt(hour, 0, 0)?).earliest()).map_or(i64::MIN, |t| t.timestamp())
}

impl Summary {
    pub fn new<Tz: TimeZone>(ledger: &Ledger, names: &Names, now: &DateTime<Tz>) -> Summary {
        struct Best<'a> { entry: Entry, account: &'a str, rank: (u8, f64) }
        let mut unique: HashMap<u64, Best> = HashMap::with_capacity(ledger.files.values().map(|r| r.entries.len()).sum());
        for (path, record) in &ledger.files {
            let owner = owner(path, record, &ledger.owners);
            let fallback = names.sessions.get(session(path, record, &ledger.owners)).map(String::as_str).or_else(|| owner.map(|o| names.name(&o.account)));
            let created = owner.map_or(f64::INFINITY, |o| o.created);
            for entry in &record.entries {
                let email = ledger.email(entry.email);
                let account = email.or(fallback).unwrap_or(UNKNOWN);
                let rank = (if email.is_some() { 0 } else if fallback.is_some() { 1 } else { 2 }, created);
                let best = unique.entry(entry.id).or_insert(Best { entry: *entry, account, rank });
                // A fork copies old messages into a new record. They belong to the first session.
                // The account breaks a tie, because the order of the files is random.
                if rank < best.rank || (rank == best.rank && account < best.account) { best.account = account; best.rank = rank; }
                if entry.output() > best.entry.output() { best.entry = *entry; }
            }
        }
        let (today, zone) = (now.date_naive(), now.timezone());
        let starts = PERIODS.map(|(name, days)| (name, days.map_or(i64::MIN, |d| start(first_day(today, d), &zone))));
        let bounds: Vec<NaiveDate> = first_day(today, CHART_DAYS).iter_days().take(CHART_DAYS as usize + 1).collect();
        let edges: Vec<i64> = bounds.iter().map(|day| start(*day, &zone)).collect();
        let mut summary = Summary { periods: PERIODS.iter().map(|(name, _)| (name.to_string(), BTreeMap::new())).collect(), days: vec![] };
        let mut chart: BTreeMap<(usize, &str), Tokens> = BTreeMap::new();
        for best in unique.values() {
            let (tokens, time) = (best.entry.tokens(), best.entry.time);
            let model = ledger.models.get(best.entry.model as usize).map_or("?", String::as_str);
            for (name, start) in starts {
                if time < start { continue; }
                let period = summary.periods.get_mut(name).expect("every period is there");
                if !period.contains_key(best.account) { period.insert(best.account.into(), Account::default()); }
                let account = period.get_mut(best.account).expect("just added");
                account.tokens += tokens;
                match account.models.get_mut(model) { Some(sum) => *sum += tokens, None => { account.models.insert(model.into(), tokens); } }
            }
            let day = edges.partition_point(|edge| *edge <= time);
            if day > 0 && day < edges.len() { *chart.entry((day - 1, best.account)).or_default() += tokens; }
        }
        summary.days = chart.into_iter().map(|((day, account), tokens)| Day { day: bounds[day], account: account.into(), tokens }).collect();
        summary
    }

    pub fn total(&self, period: &str) -> Tokens {
        self.periods.get(period).into_iter().flat_map(|p| p.values()).fold(Tokens::default(), |mut sum, a| { sum += a.tokens; sum })
    }
}
