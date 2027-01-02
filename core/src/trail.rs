//! Limits over time. Providers report only what is used now, so every reading is kept here, thinned out to what changed.
use crate::clients::{Kind, Limits};
use crate::summary::{first_day, CHART_DAYS};
use chrono::{DateTime, NaiveDate, TimeZone};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

/// Seconds that are kept: longer than the chart shows, because nobody can read them again later.
const KEPT: f64 = 400.0 * 86_400.0;

/// One reading. Time, share used in percent, and the time of the reset if the provider named one.
#[derive(Debug, Clone, Copy, PartialEq, Serialize, Deserialize)]
struct Sample(f64, f64, Option<f64>);

impl Sample {
    fn hour(&self) -> i64 { (self.0 / 3600.0).floor() as i64 }
    /// Nothing new since the other one. Some providers move the reset of an unused limit with every reading.
    fn repeats(&self, other: &Sample) -> bool {
        self.1 == other.1 && (self.1 == 0.0 || match (self.2, other.2) { (Some(a), Some(b)) => (a - b).abs() < 120.0, _ => true })
    }
}

/// Whose limits were read.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Owner {
    pub kind: Kind,
    pub account: String,
    /// Tells apart what shares an email or a name but not its limits: the organization of a Claude account, the workspace or plan
    /// of a Codex one, the key of the others. Not every source of Claude's limits knows it.
    pub part: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
struct Trail {
    #[serde(flatten)]
    owner: Owner,
    title: String,
    /// The server that reported it last, if one did.
    #[serde(default)]
    host: Option<String>,
    /// In order of time, at most one per hour and day.
    samples: Vec<Sample>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
pub struct Trails { #[serde(default)] trails: Vec<Trail> }

impl Trails {
    /// A file that cannot be understood is moved aside, never overwritten.
    pub fn load(path: &Path) -> std::io::Result<Trails> {
        let data = match std::fs::read(path) {
            Ok(data) => data,
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Trails::default()),
            Err(error) => return Err(error),
        };
        if let Ok(trails) = serde_json::from_slice(&data) { return Ok(trails); }
        crate::set_aside(path)?;
        Ok(Trails::default())
    }
    pub fn save(&self, path: &Path) -> std::io::Result<()> { crate::save_file(path, &serde_json::to_vec(self)?) }

    /// Keeps a reading. The same one again changes nothing, so a failed reading, which leaves the last one in place, adds nothing.
    /// Returns whether anything was new.
    pub fn add<Tz: TimeZone>(&mut self, owner: &Owner, host: Option<&str>, limits: &Limits, now: &DateTime<Tz>) -> bool {
        let (at, now_) = (limits.read_at, now.timestamp() as f64);
        // A time in the future comes from a clock that was wrong.
        if at > now_ + 60.0 || at < now_ - KEPT || owner.account.is_empty() { return false; }
        let day = |s: &Sample| day(s.0, &now.timezone());
        let mut is_new = false;
        for window in &limits.windows {
            if !window.used.is_finite() { continue; }
            let sample = Sample(at, window.used.clamp(0.0, 100.0), window.resets_at);
            let trail = match self.trails.iter().position(|t| t.owner == *owner && t.title == window.title) {
                Some(index) => &mut self.trails[index],
                None => { self.trails.push(Trail { owner: owner.clone(), title: window.title.clone(), host: None, samples: vec![] }); self.trails.last_mut().unwrap() }
            };
            if host.is_some() && trail.host.as_deref() != host { trail.host = host.map(Into::into); is_new = true; }
            // Where midnight is not on a full hour, the hour belongs to two days.
            if let Some(same) = trail.samples.iter_mut().rev().find(|s| s.hour() == sample.hour() && day(s) == day(&sample)) {
                // The highest of the hour stays.
                if sample.1 > same.1 { *same = sample; is_new = true; }
                continue;
            }
            let next = trail.samples.partition_point(|s| s.0 < at);
            // Every day keeps its first reading: a day without any was not read.
            if next > 0 && sample.repeats(&trail.samples[next - 1]) && day(&trail.samples[next - 1]) == day(&sample) { continue; }
            trail.samples.insert(next, sample);
            let old = trail.samples.partition_point(|s| s.0 < now_ - KEPT);
            trail.samples.drain(..old);
            is_new = true;
        }
        is_new
    }

    /// The highest share used per day, for each limit that `shows` lets through. Days without a reading are missing.
    pub fn view<Tz: TimeZone>(&self, now: &DateTime<Tz>, shows: impl Fn(&Owner, Option<&str>) -> bool) -> Vec<Value> {
        let first = first_day(now.date_naive(), CHART_DAYS);
        let mut parts: BTreeMap<&str, BTreeSet<&str>> = BTreeMap::new();
        for owner in self.trails.iter().map(|t| &t.owner).filter(|o| o.kind == Kind::Claude) { parts.entry(&owner.account).or_default().extend(owner.part.as_deref()); }
        struct Shown<'a> { id: String, owner: &'a Owner, part: Option<&'a str>, title: &'a str, days: BTreeMap<NaiveDate, Sample> }
        let mut shown: Vec<Shown> = vec![];
        for trail in self.trails.iter().filter(|t| shows(&t.owner, t.host.as_deref())) {
            // A source that names no organization means the only one there is.
            let only = parts.get(trail.owner.account.as_str()).filter(|p| trail.owner.kind == Kind::Claude && p.len() == 1).and_then(|p| p.first().copied());
            let part = trail.owner.part.as_deref().or(only);
            let id = json!([trail.owner.kind, trail.owner.account, part, trail.title]).to_string();
            let index = shown.iter().position(|s| s.id == id).unwrap_or_else(|| { shown.push(Shown { id, owner: &trail.owner, part, title: &trail.title, days: BTreeMap::new() }); shown.len() - 1 });
            for sample in &trail.samples {
                let Some(day) = day(sample.0, &now.timezone()).filter(|d| *d >= first) else { continue };
                shown[index].days.entry(day).and_modify(|best| if sample.1 > best.1 { *best = *sample; }).or_insert(*sample);
            }
        }
        shown.into_iter().filter(|s| !s.days.is_empty()).map(|s| json!({
            "id": s.id, "kind": s.owner.kind, "account": s.owner.account, "part": s.part, "title": s.title,
            "days": s.days.iter().map(|(day, sample)| (day.to_string(), json!({"used": sample.1, "at": sample.0}))).collect::<serde_json::Map<_, _>>(),
        })).collect()
    }
}

fn day<Tz: TimeZone>(at: f64, zone: &Tz) -> Option<NaiveDate> { zone.timestamp_opt(at as i64, 0).single().map(|t| t.date_naive()) }

#[cfg(test)]
mod tests {
    use super::*;
    use crate::clients::Window;
    use chrono::FixedOffset;

    fn owner(part: Option<&str>) -> Owner { Owner { kind: Kind::Claude, account: "a@b.c".into(), part: part.map(Into::into) } }
    fn read(at: &str, used: f64, resets_at: Option<f64>) -> Limits {
        Limits { windows: vec![Window { title: "Week".into(), used, resets_at, duration: None }], read_at: time(at).timestamp() as f64, ..Limits::default() }
    }
    fn time(at: &str) -> DateTime<FixedOffset> { DateTime::parse_from_rfc3339(&format!("{at}:00+03:00")).unwrap() }
    fn all(_: &Owner, _: Option<&str>) -> bool { true }

    #[test]
    fn readings_are_thinned_out_and_days_without_one_stay_unknown() {
        let (mut trails, now) = (Trails::default(), time("2027-01-05T12:00"));
        let mut add = |at, used, reset| trails.add(&owner(None), None, &read(at, used, reset), &now);
        assert!(add("2027-01-01T10:05", 40.0, Some(5e9)));
        assert!(!add("2027-01-01T10:05", 40.0, Some(5e9)), "the same reading again, as after a failure");
        assert!(add("2027-01-01T10:20", 55.0, Some(5e9)) && !add("2027-01-01T10:40", 3.0, Some(6e9)), "the highest of an hour stays");
        assert!(!add("2027-01-01T11:10", 55.0, Some(5e9 + 1.0)), "nothing changed");
        assert!(add("2027-01-02T00:01", 55.0, Some(5e9)), "every day keeps its first reading");
        assert!(add("2027-01-04T09:00", 0.0, Some(7e9)) && !add("2027-01-04T10:00", 0.0, Some(8e9)), "the reset of an unused limit moves");
        // An older one, from another source, goes to its place.
        assert!(add("2026-12-30T09:00", 120.0, None) && !add("2026-12-30T09:00", 120.0, None));
        assert!(!add("2027-01-06T09:00", 9.0, None) && !add("2025-01-06T09:00", 9.0, None), "the future, and what is too old");
        let view = trails.view(&now, all);
        let days: Vec<(&str, f64)> = view[0]["days"].as_object().unwrap().iter().map(|(d, v)| (d.as_str(), v["used"].as_f64().unwrap())).collect();
        assert_eq!(days, [("2026-12-30", 100.0), ("2027-01-01", 55.0), ("2027-01-02", 55.0), ("2027-01-04", 0.0)]);
        assert_eq!(view[0]["days"]["2027-01-01"]["at"], time("2027-01-01T10:20").timestamp() as f64);
    }

    #[test]
    fn sources_of_one_account_meet_and_organizations_stay_apart() {
        let (mut trails, now) = (Trails::default(), time("2027-01-05T12:00"));
        trails.add(&owner(None), Some("box"), &read("2027-01-01T10:00", 70.0, None), &now);
        trails.add(&owner(Some("One")), None, &read("2027-01-01T12:00", 80.0, None), &now);
        let view = trails.view(&now, all);
        assert_eq!((view.len(), &view[0]["part"], &view[0]["days"]["2027-01-01"]["used"]), (1, &json!("One"), &json!(80.0)));
        assert!(trails.view(&now, |_, host| host == Some("box"))[0]["days"]["2027-01-01"]["used"] == 70.0);
        trails.add(&owner(Some("Two")), None, &read("2027-01-01T12:00", 10.0, None), &now);
        assert_eq!(trails.view(&now, all).len(), 3);
        // Plans and keys are never mixed.
        for part in [None, Some("Plus")] { trails.add(&Owner { kind: Kind::Codex, ..owner(part) }, None, &read("2027-01-01T12:00", 10.0, None), &now); }
        assert_eq!(trails.view(&now, all).len(), 5);
    }

    #[test]
    fn midnight_inside_an_hour_adds_nothing_twice() {
        let time = |at: &str| DateTime::parse_from_rfc3339(&format!("{at}:00+05:30")).unwrap();
        let (mut trails, now) = (Trails::default(), time("2027-01-05T12:00"));
        let mut add_all = || ["2027-01-01T20:00", "2027-01-01T23:50", "2027-01-02T00:10", "2027-01-02T00:20"].iter().zip([30.0, 40.0, 41.0, 35.0]).fold(false, |is_new, (at, used)| {
            trails.add(&owner(None), None, &Limits { read_at: time(at).timestamp() as f64, ..read("2027-01-01T00:00", used, None) }, &now) | is_new
        });
        assert!(add_all() && !add_all() && !add_all());
        assert!(trails.trails[0].samples.len() == 3 && trails.trails[0].samples.is_sorted_by(|a, b| a.0 < b.0));
        let view = trails.view(&now, all);
        assert_eq!((&view[0]["days"]["2027-01-01"]["used"], &view[0]["days"]["2027-01-02"]["used"]), (&json!(40.0), &json!(41.0)));
    }

    #[test]
    fn the_file_is_read_back_and_a_broken_one_is_kept() {
        let folder = std::env::temp_dir().join(format!("gaugewell-trails-{}", uuid::Uuid::new_v4()));
        let (file, now, mut trails) = (folder.join("limits.json"), time("2027-01-05T12:00"), Trails::load(&folder.join("limits.json")).unwrap());
        trails.add(&owner(Some("One")), Some("box"), &read("2027-01-01T10:00", 70.5, Some(5e9)), &now);
        trails.save(&file).unwrap();
        assert_eq!(Trails::load(&file).unwrap(), trails);
        std::fs::write(&file, "{").unwrap();
        assert_eq!(Trails::load(&file).unwrap(), Trails::default());
        assert!(crate::paths::children(&folder).iter().any(|p| crate::paths::name(p).contains("unreadable")));
        std::fs::remove_dir_all(folder).unwrap();
    }
}
