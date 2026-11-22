ssc install rangestat
ssc install asreg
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

browse

egen firm = group(ticker)
xtset firm block                 // weekly panel; L./F. = previous/next week

*==========================================================
* 1. Clean broken prices (bad_px = impossible daily return in the week)
*==========================================================
replace ret          = . if bad_px == 1
replace ret_d_sum    = . if bad_px == 1
replace ret_d_sq_sum = . if bad_px == 1
replace n_ret        = . if bad_px == 1

*==========================================================
* 2. Dependent variable
*==========================================================
* weekly simple return; rf is the same for every stock in a week,
* so in a cross-section it only moves the intercept
gen ret_lead = F.ret             // prediction form: return in week t+1

*==========================================================
* 3. Abnormal attention (n_articles = filtered headline count)
*    OPEN DECISION: baseline length / rule (see pipeline doc)
*==========================================================
* (a) current spec: above the average of the previous 3 weeks
gen ma3_attn  = (L1.n_articles + L2.n_articles + L3.n_articles)/3
gen abn_attn3 = n_articles > ma3_attn if !missing(n_articles, ma3_attn)

* (b) alternative: 52-week baseline, at least 2x and at least 3 articles
rangestat (mean) ma52_attn=n_articles (count) nwk_attn=n_articles, ///
    interval(block -52 -1) by(firm)
replace ma52_attn = . if nwk_attn < 52
gen abn_attn52 = (n_articles >= 2*ma52_attn & n_articles >= 3) ///
    if !missing(n_articles, ma52_attn)

* (c) continuous version
gen abn_attn_c = ln(1 + n_articles) - ln(1 + ma52_attn)

*==========================================================
* 4. Sentiment (FinBERT counts; sum to n_articles)
*==========================================================
gen net_tone  = (agg_positive - agg_negative) / n_articles if n_articles > 0
gen pos_share = agg_positive / n_articles if n_articles > 0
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
* allow gaps instead: replace ">= 52" with e.g. ">= 40"

*==========================================================
* 6. Size: log average daily dollar volume, weeks t-11 .. t
*    (alternative: log market equity from SEC)
*==========================================================
rangestat (sum) dv12=dollar_volume nd12=n_days (count) nwk_dv=dollar_volume, ///
    interval(block -11 0) by(firm)
gen size_dv = ln(dv12 / nd12) if nwk_dv == 12 & dv12 > 0

gen size_me = ln(market_equity) if foreign_filer == 0 & cik_shared == 0 & market_equity > 0

*==========================================================
* 7. Value: book-to-market (SEC)
*==========================================================
gen bm = book_equity / market_equity if foreign_filer == 0 & cik_shared == 0
* common choice: drop negative book equity
replace bm = . if book_equity <= 0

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
label var abn_attn52 "AbnAttn: n >= 2x 52-wk avg and >= 3"
label var abn_attn_c "AbnAttn continuous: ln(1+n) - ln(1+52-wk avg)"
label var net_tone   "(pos - neg) / n"
label var abn_pos3   "AbnPosAttn: n > avg of previous 3 weeks"
label var abn_neg3   "AbnNegAttn: n > avg of previous 3 weeks"
label var vol52      "SD of daily returns, past 52 weeks"
label var size_dv    "ln avg daily dollar volume, 12 weeks"
label var size_me    "ln market equity"
label var bm         "Book-to-market"
label var mom        "Return t-11..t-2"
label var earn       "Earnings week (8-K 2.02, else 10-Q/10-K)"
label var ret_lag    "Return t-1"

summarize ret ret_lead abn_attn3  abn_attn52 abn_attn_c abn_pos3 abn_neg3 net_tone vol52 size_dv bm mom earn ret_lag

*==========================================================
* 11. Fama-MacBeth (one cross-section per week, Newey-West s.e.)
*==========================================================
* attribution form (same week)
asreg ret abn_attn3 vol52 size_dv bm mom earn ret_lag, fmb //raw abnormal attention
* prediction form (next week)
asreg ret_lead abn_attn3 vol52 size_dv bm mom earn ret, fmb //raw abnormal attention

* attribution form (same week)
asreg ret abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret_lag, fmb //+ve abnormal sentiment
* prediction form (next week)
asreg ret_lead abn_pos3 abn_neg3 vol52 size_dv bm mom earn ret, fmb //+ve abnormal sentiment

log close

