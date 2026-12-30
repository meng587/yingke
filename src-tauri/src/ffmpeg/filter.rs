pub fn hdr_kind_of_transfer(t: &str) -> &'static str {
    match t.to_lowercase().as_str() {
        "arib-std-b67" => "hlg",
        "smpte2084" => "pq",
        _ => "",
    }
}

pub fn build_hdr_filters(kind: &str) -> String {
    let e = "(val/65535)";
    let lin = if kind == "pq" {
        let m1 = 0.1593017578125f64;
        let m2 = 78.84375f64;
        let c1 = 0.8359375f64;
        let c2 = 18.8515625f64;
        let c3 = 18.6875f64;
        let pw = format!("pow({}, {:.10})", e, 1.0 / m2);
        format!(
            "pow(max(10000*pow(max({}-{},0)/max({}-{}*{},0.00001),{:.10})/1000,0),0.535)",
            pw, c1, c2, c3, pw, 1.0 / m1
        )
    } else {
        let inv = format!("if(lte({},0.5),pow({},2)/3,(exp(({}-0.55991073)/0.17883277)+0.28466892)/12)", e, e, e);
        format!("pow(max({},0),0.64)", inv)
    };
    let lc = format!("min(max({},0),1)", lin);
    let ex = format!("65535*if(lte({},0.0031308),12.92*{},1.055*pow({},1/2.4)-0.055)", lc, lc, lc);
    let hk = [1.10985, -0.54695, -0.06285, -0.13975, 0.6574, -0.0177, -0.06525, -0.20605, 0.7712];
    let mix = format!(
        "colorchannelmixer=rr={}:rg={}:rb={}:gr={}:gg={}:gb={}:br={}:bg={}:bb={}",
        hk[0], hk[1], hk[2], hk[3], hk[4], hk[5], hk[6], hk[7], hk[8]
    );
    format!(
        "scale=in_color_matrix=bt2020:in_range=tv,format=rgb48le,lutrgb=r='{}':g='{}':b='{}',{},colorchannelmixer=rr=2:gg=2:bb=2,scale=out_color_matrix=bt709:out_range=tv,format=yuv420p,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709",
        ex, ex, ex, mix
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn hdr_kind_maps_standard_transfers() {
        assert_eq!(hdr_kind_of_transfer("arib-std-b67"), "hlg");
        assert_eq!(hdr_kind_of_transfer("SMPTE2084"), "pq");
        assert_eq!(hdr_kind_of_transfer("bt709"), "");
        assert!(build_hdr_filters("pq").contains("colorchannelmixer"));
        assert!(build_hdr_filters("hlg").contains("colorchannelmixer"));
    }
}
