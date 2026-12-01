ssc install rangestat
ssc install asreg
ssc install estout   // once
	
*==========================================================
* 0. Setup and load
*==========================================================
clear all
set more off
cd "C:\Users\Richard\Downloads\ECO375 Term Project\Regression Stata"
capture log close
log using "define_variables.log", text replace

* one-time installs (comment out after first run)
* ssc install rangestat
* ssc install asreg

import delimited "sec_controls_weekly_2018-03_2020-02.csv", clear asdouble
tempfile sec
save `sec'

import delimited "panel_weekly_filtered_2018-03_2020-02.csv", clear asdouble
merge 1:1 ticker block using `sec'
assert _merge == 3
drop _merge

egen firm = group(ticker)
xtset firm block                 // weekly panel; L./F. = previous/next week

*==========================================================
* 1. Clean broken prices (bad_px = impossible daily return in the week)
*==========================================================
gen byte bad = (bad_px == 1)                          /// impossible daily move
             | (high > 1000000 & !missing(high))       /// impossible price level
             | (ret <= -0.99 & !missing(ret))          //  99%+ weekly loss = exit from a bad spike
foreach v of varlist ret ret_d_sum ret_d_sq_sum n_ret dollar_volume {
    replace `v' = . if bad
}

*==========================================================
* 2. Dependent variable
*==========================================================
* weekly simple return; rf is the same for every stock in a week,
* so in a cross-section it only moves the intercept
gen ret_lead = F.ret             // prediction form: return in week t+1

*==========================================================
* 3. Abnormal attention (n_articles = filtered headline count)
*==========================================================
* (a) current spec: above the average of the previous 3 weeks
gen ma3_attn  = (L1.n_articles + L2.n_articles + L3.n_articles)/3
gen abn_attn3 = n_articles > ma3_attn if !missing(n_articles, ma3_attn)

*==========================================================
* 4. Sentiment (FinBERT counts; sum to n_articles)
*==========================================================
* abnormal attention independent 
gen ma3_pos  = (L1.agg_positive + L2.agg_positive + L3.agg_positive)/3
gen abn_pos3 = agg_positive > ma3_pos if !missing(agg_positive, ma3_pos)

* abnormal attention independent 
gen ma3_neg  = (L1.agg_negative + L2.agg_negative + L3.agg_negative)/3
gen abn_neg3 = agg_negative > ma3_neg if !missing(agg_negative, ma3_neg)
*==========================================================
* 5. Market risk proxy: SD of daily returns over the past 52 weeks (t-52 .. t-1)
*==========================================================
rangestat (sum) S1=ret_d_sum S2=ret_d_sq_sum N=n_ret (count) nwk_vol=n_ret, ///
    interval(block -52 -1) by(firm)
gen vol52 = sqrt((S2 - S1^2/N) / (N - 1)) if nwk_vol >= 52 & N > 1

*==========================================================
* 6. Size: log average daily dollar volume, weeks t-11 .. t
*    (alternative: log market equity from SEC)
*==========================================================
rangestat (sum) dv12=dollar_volume nd12=n_days (count) nwk_dv=dollar_volume, ///
    interval(block -11 0) by(firm)
gen size_dv = ln(dv12 / nd12) if nwk_dv == 12 & dv12 > 0

*==========================================================
* 7. Value: book-to-market (SEC)
*==========================================================
gen bm = book_equity / market_equity if foreign_filer == 0 & cik_shared == 0
* common choice: drop negative book equity
replace bm = . if book_equity <= 0
replace bm = . if bm > 100        // SEC share-count errors (e.g. BKR reported at 100 shares)
*==========================================================
* 8. Momentum: compounded return, weeks t-11 .. t-2 (skips t-1)
*==========================================================
gen lr = ln(1 + ret)
rangestat (sum) lr_mom=lr (count) nwk_mom=lr, interval(block -11 -2) by(firm)
gen mom = exp(lr_mom) - 1 if nwk_mom == 10
drop lr

*==========================================================
* 9. Controls: earnings week, last week's return
*==========================================================
bysort firm: egen any8k = max(earn_8k)
gen earn = cond(any8k == 1, earn_8k, filing_10qk) if sec_matched == 1

gen ret_lag = L.ret

*==========================================================
* 10. Keep the analysis sample (AFTER all lags / rolling windows)
*==========================================================
keep if pre_sample == 0

label var ret        "Weekly return (simple)"
label var ret_lead   "Next-week return"
label var abn_attn3  "AbnAttn: n > avg of previous 3 weeks"
label var abn_pos3   "AbnPosAttn: n > avg of previous 3 weeks"
label var abn_neg3   "AbnNegAttn: n > avg of previous 3 weeks"
label var vol52      "SD of daily returns, past 52 weeks"
label var size_dv    "ln avg daily dollar volume, 12 weeks"
label var bm         "Book-to-market"
label var mom        "Return t-11..t-2"
label var earn       "Earnings week (8-K 2.02, else 10-Q/10-K)"
label var ret_lag    "Return t-1"

summarize ret ret_lead abn_attn3 abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag

*==========================================================
* 11. Fama-MacBeth (one cross-section per week, Newey-West s.e.)
*==========================================================
asreg ret      abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag, fmb newey(4)
asreg ret_lead abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret,     fmb newey(4)

*==========================================================
* 12. Export Summary Stats 
*==========================================================
estpost summarize ret ret_lead abn_pos3 abn_neg3 abn_attn3 ///
    vol52 size_dv bm mom earn ret_lag if pre_sample == 0

esttab using "sumstats.tex", replace booktabs label nonumber nomtitle noobs ///
    cells("count(fmt(%12.0fc) label(Obs)) mean(fmt(%9.4f) label(Mean)) sd(fmt(%9.4f) label(Std. dev.)) min(fmt(%9.4f) label(Min)) max(fmt(%9.4f) label(Max))") ///
    title("Summary statistics, weekly panel, March 2018 -- February 2020")
	

*==========================================================
* 13. Export regression table
*==========================================================
eststo clear

eststo attr: asreg ret      abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag, fmb newey(4)
estadd scalar weeks = 104

eststo pred: asreg ret_lead abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret,     fmb newey(4)
estadd scalar weeks = 103

esttab attr pred using "results.tex", replace booktabs label    ///
    rename(ret ret_lag)                                         ///
    b(%9.4f) se(%9.4f) star(* 0.10 ** 0.05 *** 0.01)            ///
    mtitles("Same week (\(r_{i,t}\))" "Next week (\(r_{i,t+1}\))") ///
    order(abn_pos3 abn_neg3)                                    ///
    stats(N weeks r2, fmt(%12.0fc %9.0f %9.3f)                  ///
          labels("Observations" "Weeks (\(T\))" "Average \(R^2\)")) ///
    title("Fama--MacBeth regressions of weekly returns")        ///
    nonotes addnotes("Newey--West standard errors (4 lags) of the weekly coefficients in parentheses. Returns in decimals." ///
                     "\sym{*} \(p<0.10\), \sym{**} \(p<0.05\), \sym{***} \(p<0.01\)")
					 
* Mark the same-week regression sample (rows with no missing model variables)
gen byte insample = !missing(ret, abn_pos3, abn_neg3, vol52, size_dv, bm, mom, earn, ret_lag)
count if insample      // should be 247,253

estpost summarize ret ret_lead ret_lag abn_pos3 abn_neg3 vol52 size_dv bm mom earn if insample
esttab using "sumstats_reg.tex", replace booktabs label nonumbers nomtitles   ///
    cells("count(fmt(%12.0fc)) mean(fmt(%9.4f)) sd(fmt(%9.4f)) min(fmt(%9.4f)) max(fmt(%9.4f))") ///
    collabels("Obs" "Mean" "Std. dev." "Min" "Max")                           ///
    title("Summary statistics, regression sample")
*==========================================================
* 14. The 103 weekly cross-sections (prediction form)
*==========================================================
preserve

* one regression per week; keep coefficients, SEs, N, R2 and F-test
statsby _b _se n=e(N) r2=e(r2) F=e(F) dfm=e(df_m) dfr=e(df_r) ///
    if block <= 103, by(block) clear: ///
    regress ret_lead abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret
rename _eq2_* *
* p-value of each week's F-test (all slopes jointly zero)
gen pF = Ftail(dfm, dfr, F)

*---- 1. Full weekly list
list block _b_abn_pos3 _se_abn_pos3 _b_abn_neg3 F pF n r2, noobs sep(0)

*---- 2. Check: means of weekly coefficients = Fama-MacBeth estimates
summarize _b_abn_pos3 _b_abn_neg3

*---- 3. Consistency of the AbnPos effect
count if _b_abn_pos3 > 0

*---- 4. F-statistics: high / low / average
summarize F, detail
local Fmax = r(max)
local Fmin = r(min)
display "Highest and lowest F weeks:"
list block F pF n r2 if F == `Fmax' | F == `Fmin', noobs
count if pF < 0.05

*---- 5. Independence check (supports plain FM standard errors)
tsset block
corrgram _b_abn_pos3, lags(4)

*---- 6. Chart: weekly AbnPos coefficient over time
quietly summarize _b_abn_pos3
local m = r(mean)
twoway (bar _b_abn_pos3 block, barwidth(0.8)),                  ///
    yline(0, lcolor(black)) yline(`m', lpattern(dash))          ///
    ytitle("Weekly coefficient on AbnPos") xtitle("Week")       ///
    title("Prediction form: 103 weekly cross-sections")
graph export "fm_weekly_abnpos.png", replace width(2000)

*---- 7. Save everything
export delimited using "fm_weekly_coefs_pred.csv", replace

restore
*==========================================================
* 15. The 104 weekly cross-sections (attribution form)
*==========================================================
preserve

* one regression per week; keep coefficients, SEs, N, R2 and F-test
statsby _b _se n=e(N) r2=e(r2) F=e(F) dfm=e(df_m) dfr=e(df_r) ///
    if block <= 104, by(block) clear: ///
    regress ret abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag
rename _eq2_* *
* p-value of each week's F-test (all slopes jointly zero)
gen pF = Ftail(dfm, dfr, F)

*---- 1. Full weekly list
list block _b_abn_pos3 _se_abn_pos3 _b_abn_neg3 F pF n r2, noobs sep(0)

*---- 2. Check: means of weekly coefficients = Fama-MacBeth estimates
summarize _b_abn_pos3 _b_abn_neg3

*---- 3. Consistency of the AbnPos effect
count if _b_abn_pos3 > 0

*---- 4. F-statistics: high / low / average
summarize F, detail
local Fmax = r(max)
local Fmin = r(min)
display "Highest and lowest F weeks:"
list block F pF n r2 if F == `Fmax' | F == `Fmin', noobs
count if pF < 0.05

*---- 5. Independence check (supports plain FM standard errors)
tsset block
corrgram _b_abn_pos3, lags(4)

*---- 6. Chart: weekly AbnPos coefficient over time
quietly summarize _b_abn_pos3
local m = r(mean)
twoway (bar _b_abn_pos3 block, barwidth(0.8)),                  ///
    yline(0, lcolor(black)) yline(`m', lpattern(dash))          ///
    ytitle("Weekly coefficient on AbnPos") xtitle("Week")       ///
    title("Attribution form: 104 weekly cross-sections")
graph export "fm_weekly_abnpos_same.png", replace width(2000)

*---- 7. Save everything
export delimited using "fm_weekly_coefs_same.csv", replace

restore

*==========================================================
* 16. Time series of the weekly AbnPos coefficient (both forms)
*==========================================================

*---- week number -> calendar date (for the x-axis)
preserve
keep block block_start
duplicates drop
gen wdate = date(block_start, "YMD")
format wdate %tdMon_CCYY
keep block wdate
tempfile dates
save `dates'
restore

*---- attribution form: one coefficient per week
preserve
statsby b_same=_b[abn_pos3] if block <= 104, by(block) clear: ///
    regress ret abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag
tempfile same
save `same'
restore

*---- prediction form, then combine
preserve
statsby b_next=_b[abn_pos3] if block <= 103, by(block) clear: ///
    regress ret_lead abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret
merge 1:1 block using `same', nogenerate
merge 1:1 block using `dates', keep(match) nogenerate
sort wdate

* in percentage points for readability
gen same_pp = 100*b_same
gen next_pp = 100*b_next
quietly summarize same_pp
local ms = r(mean)
quietly summarize next_pp
local mn = r(mean)

*---- (a) two panels, each on its own scale
twoway line same_pp wdate, lcolor(navy)                                ///
    yline(0, lcolor(gs10) lpattern(solid))                             ///
    yline(`ms', lcolor(navy) lpattern(dash))                           ///
    ytitle("pp") xtitle("") title("Same week form")      ///
    tlabel(01mar2018 01sep2018 01mar2019 01sep2019 01feb2020, format(%tdMon_CCYY)) ///
    graphregion(color(white)) name(g1, replace)

twoway line next_pp wdate, lcolor(maroon)                              ///
    yline(0, lcolor(gs10) lpattern(solid))                             ///
    yline(`mn', lcolor(maroon) lpattern(dash))                         ///
    ytitle("pp") xtitle("") title("Next week form")       ///
    tlabel(01mar2018 01sep2018 01mar2019 01sep2019 01feb2020, format(%tdMon_CCYY)) ///
    graphregion(color(white)) name(g2, replace)

graph combine g1 g2, cols(1) xcommon imargin(small)                    ///
    xsize(8) ysize(6) iscale(1) graphregion(color(white))
graph export "fm_abnpos_timeseries_panels.pdf", replace

export delimited using "fm_abnpos_weekly_both.csv", replace
restore

*==========================================================
* 16. F-test on AbnAttn Variables
*==========================================================

* Same week
estimates restore attr
test abn_pos3 abn_neg3

* Next week
estimates restore pred
test abn_pos3 abn_neg3

asreg ret abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag if insample, fmb newey(4)   // avg R² = 0.052
asreg ret                   vol52 size_dv bm mom earn ret_lag if insample, fmb newey(4)   // avg R² = 0.0429

log close

