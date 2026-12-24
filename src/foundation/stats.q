/ stats.q - normal distribution helpers used throughout uqf.
/ ncdf/npdf use the Abramowitz & Stegun 7.1.26 rational approximation to
/ the error function (max absolute error ~1.5e-7).
/ inv_ncdf uses Peter Acklam's rational approximation to the inverse
/ standard normal CDF (max relative error ~1.15e-9), released by its
/ author into the public domain. See:
/ https://web.archive.org/web/20151030215612/http://home.online.no/~pjacklam/notes/invnorm/
/ .

\d .

/ The constant pi, used by npdf.
.qf.math.PI:acos -1;

/ Evaluate a polynomial at x via Horner's method - the one place q's lack
/ of operator precedence for hand-written Horner chains is worked out and
/ tested, so no other formula in this repo has to re-derive it. See the
/ kdb-q-conventions skill for why (`a*x+b` means `a*(x+b)` in q, not
/ `(a*x)+b`, which silently broke early drafts of this function).
/ @param coeffs polynomial coefficients, highest degree first, constant
/   term last (as in numpy.polyval)
/ @param x the point to evaluate the polynomial at
/ @return coeffs[0]*x^n + coeffs[1]*x^(n-1) + ... + coeffs[n]
/ @eg .qf.math.horner_eval[2 3 4;5]  -> 69 (i.e. 2*5*5+3*5+4)
.qf.math.horner_eval:{[coeffs;x]
    {[x;acc;c] (acc*x)+c}[x;]/[first coeffs;1 _ coeffs]};

/ Standard normal probability density function n(x).
/ @param x point(s) to evaluate at (atom or vector)
/ @return the standard normal density at x
/ @eg .qf.math.npdf 0f  -> 0.3989423
.qf.math.npdf:{[x] exp[-0.5*x*x] % sqrt 2*.qf.math.PI};

/ Standard normal cumulative distribution function N(x).
/ .
/ The tail beyond |x| is computed directly, as 0.5*erfc(|x|/sqrt 2), and the
/ left tail returned as it is: forming 1-erfc first and subtracting it back
/ from 1 cancelled every digit below 1e-16, so N(-10) read 0 and an option
/ deep out of the money priced 0 at any vol up to 8.8% (#3154).
/ @param x point(s) to evaluate at (atom or vector)
/ @return P(Z is at most x) for a standard normal Z
/ @eg .qf.math.ncdf 1.96  -> 0.9750022
/ @eg 0<.qf.math.ncdf -10f  -> 1b
.qf.math.ncdf:{[x]
    coeffs:1.061405429 -1.453152027 1.421413741 -0.284496736 0.254829592 0f; / a5 a4 a3 a2 a1 0, highest degree first
    z:(abs x)%sqrt 2f;
    t:1%(1+(0.3275911*z));
    poly:.qf.math.horner_eval[coeffs;t];
    tail:0.5*poly*exp neg z*z;
    ?[x<0;tail;?[x=0;0.5;1-tail]]};

/ Inverse standard normal CDF (probit function).
/ @param p probability, strictly within (0,1); an atom or a list of atoms
/ @return x such that ncdf[x]~p
/ @throws error if any element of p is not strictly between 0 and 1
/ @eg .qf.math.inv_ncdf 0.95  -> 1.644854 (the one-tailed 95% z-score)
.qf.math.inv_ncdf:{[p]
    if[not all(p>0)&(p<1); '"inv_ncdf: p must be strictly between 0 and 1"];
    a:-39.69683028665376 220.9460984245205 -275.9285104469687 138.3577518672690 -30.66479806614716 2.506628277459239;
    b:-54.47609879822406 161.5858368580409 -155.6989798598866 66.80131188771972 -13.28068155288572,1f;
    c:-0.007784894002430293 -0.3223964580411365 -2.400758277161838 -2.549732539343734 4.374664141464968 2.938163982698783;
    d:0.007784695709041462 0.3224671290700398 2.445134137142996 3.754408661907416,1f;
    plow:0.02425; phigh:1-plow;
    one:{[a;b;c;d;plow;phigh;p]
        $[p<plow;
            [q:sqrt neg 2*log p;
             .qf.math.horner_eval[c;q] % .qf.math.horner_eval[d;q]];
          p>phigh;
            [q:sqrt neg 2*(log 1-p);
             neg .qf.math.horner_eval[c;q] % .qf.math.horner_eval[d;q]];
            [q:p-0.5; r:q*q;
             (.qf.math.horner_eval[a;r]*q) % .qf.math.horner_eval[b;r]]]};
    $[0>type p; one[a;b;c;d;plow;phigh;p]; one[a;b;c;d;plow;phigh] each p]};

/ Round to the nearest whole number, a half away from zero, the same on every interpreter: q's `long$ rounds a half
/ away from zero on KDB-X and to even on PeachQ, so 2.5 was 3 on one and 2 on the other, and a figure rounded by it
/ came out differently on the two (#3265).
/ @param x a number or a numeric vector
/ @return x rounded to whole numbers, as longs; a null stays null
/ @eg .qf.math.round_half_away -2.5 0.5 1.4 2.5  -> -3 1 1 3
.qf.math.round_half_away:{[x]
    if[(abs type x) in 1 4 5 6 7h; :"j"$x];
    / Adding 0.5 can round a large odd whole number up to the next integer.
    magnitude:abs x;
    whole:floor magnitude;
    up:0<=(magnitude-whole)-0.5;
    (signum x)*(whole+up)};

/ Does a series not vary, once floating-point noise is set aside? A constant series has a variance of 0 in exact
/ arithmetic but of a few units in the last place in floats, and how many depends on the interpreter (var 40#0.3 is
/ 3e-33 on KDB-X and 0 on PeachQ), so a guard written var>0 let noise decide: a regression slope divided by that
/ noise came out at 1e13 on one interpreter and a plain number on the other (#3265). The variance is compared with
/ the mean square, so the test does not depend on the series' unit.
/ @param x a numeric vector; nulls are left out
/ @return 1b when the variance is at most 1e-10 of the mean square (an all-zero series is flat), or with fewer than two values
/ @eg .qf.math.is_flat 40#0.3  -> 1b
/ @eg .qf.math.is_flat 1 2 3f  -> 0b
.qf.math.is_flat:{[x]
    v:"f"$x where not null x;
    $[2>count v; 1b; (var v)<=1e-10*avg v*v]};

/ Is a series one value, by q's tolerant =? The variance of identical floats is a few ulps of noise (var 40#0.3 is 5e-33
/ on KDB-X), but unlike is_flat this tests the extremes, not the variance relative to the level: a real spread on a large
/ level (a EURUSD mid with sd 4e-6, a BTC mid, a nanosecond timestamp) is NOT constant and is_flat would call it flat.
/ @param x a numeric vector; nulls are left out
/ @return 1b when the largest and smallest value are tolerantly equal, or with fewer than two values
/ @eg .qf.math.is_constant 40#0.3  -> 1b
/ @eg .qf.math.is_constant 1.1+1e-6*til 3  -> 0b
.qf.math.is_constant:{[x]
    v:"f"$x where not null x;
    $[2>count v; 1b; (max v)=min v]};

\d .
