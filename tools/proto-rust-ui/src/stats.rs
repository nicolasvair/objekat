//! Médiane, p95 et maximum d'une série de temps.

#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub struct Summary {
    pub count: usize,
    pub median: f64,
    pub p95: f64,
    pub max: f64,
}

/// Rang le plus proche : une valeur rendue est toujours une valeur mesurée.
pub fn summary(values: &[f64]) -> Summary {
    if values.is_empty() {
        return Summary::default();
    }
    let mut v = values.to_vec();
    v.sort_by(f64::total_cmp);
    let at = |q: f64| v[((q * v.len() as f64).ceil() as usize).clamp(1, v.len()) - 1];
    Summary { count: v.len(), median: at(0.5), p95: at(0.95), max: v[v.len() - 1] }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn percentiles() {
        let v: Vec<f64> = (1..=100).rev().map(f64::from).collect();
        assert_eq!(summary(&v), Summary { count: 100, median: 50.0, p95: 95.0, max: 100.0 });
        assert_eq!(summary(&[7.0]), Summary { count: 1, median: 7.0, p95: 7.0, max: 7.0 });
        assert_eq!(summary(&[]).count, 0);
    }
}
