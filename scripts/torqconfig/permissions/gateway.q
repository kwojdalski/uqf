/ scripts/torqconfig/permissions/gateway.q - the roles the query policy
/ applies to, on every gateway.
/ .
/ Loaded by scripts/torqcode/handlers/pmusers.q after TorQ's own
/ permissions/default.q, which defines admin, administrator and systemuser.
/ TorQ itself reads permission files only from KDBCONFIG and KDBAPPCONFIG,
/ which is why a handler loads this one.
/ .
/ An ordinary role is granted the validated entry points and nothing else:
/ no .gw.syncexec, no select, no lambda. The gateway connects to the
/ backends as its own process user, and an ordinary login is in neither
/ rdb1's nor hdb1's access list, so going round the gateway is refused at
/ login.
/ .
/ The users holding these roles, and their passwords, are
/ gateway_users.csv beside this file.

\d .pm

/ The comparison operators getdata's filters carry as values, (=;`EURUSD): the only
/ functions an argument may hold. Each only compares what it is given.
filterops:(=;<>;<;<=;>;>=;in;within;like;not)

/ Private: is v plain data - no function and no file symbol anywhere in it?
/ (the check .qetl.io.remote.plain makes; the gateway has no src/etl.) A filter
/ operator counts as data.
plaindata:{[v]
    t:type v;
    $[t within 100 112h; any v~/:filterops;
      t in -11 11h; not any ":"=first each string (),v;
      0h=t; all .z.s each v;
      98h=t; .z.s value flip v;
      99h=t; (.z.s key v) and .z.s value v;
      1b]}

/ The paramcheck of every ordinary grant: the arguments are data. TorQ's
/ checks ran `{1b}` here, and a function value among the arguments of a
/ granted call is more than data: a string query is `value`d whole after only
/ its head is checked, so the lambda ran as the caller (#1).
/ @param d the call's parameters, name!argument; pdict adds the function itself under a null key
plainargs:{[d] plaindata (enlist`)_d}

/ A string query is evaluated whole after TorQ checks only its head, so what
/ an ordinary caller may put in its arguments is constants - as parse gives
/ them: no function, no variable reference (a bare symbol), no general list (a
/ call or a mixed-list literal). The frontend never sends a string: it sends
/ the name and the arguments as values, which are not evaluated.
/ @param a the parse tree's arguments
constargs:{[a] $[0h=type a; all .z.s each a; (-11h=type a) or 99h=type a; 0b; plaindata a]}

/ A caller without the wildcard grant may send one shape only: a call of a named
/ function, whose arguments are constants (a string) or plain data (a value
/ list). TorQ checks the head only when it is a name, and runs any other query -
/ a lambda, a projection, `@[...]`, a sequence of expressions - as the caller
/ once its variable reads pass, so the guard refuses every other head. A process
/ login (systemuser: backend replies carry tables, `:` symbols) is not held to it.
requ:{[f;u;q]
    if[enabled and not (fchk[u;ALL;()] or `systemuser in exec role from userrole where user=u);
        t:$[10h=type q; parse q; parsequery q];
        if[not -11h=type first t;
            '"pm: this role may only call a named function, no expression or lambda"];
        if[not $[10h=type q; all constargs each 1_t; plaindata 1_(),t];
            '"pm: a query for this role carries constants only, no expression"]];
    f[u;q]}[requ]

\d .

/ Reads the exposed tables through getdata, under their table policy.
.pm.addrole[`analyst;"reads exposed tables through .dataaccess.getdata, under querypolicy.csv"]
.pm.grantfunction[`.dataaccess.getdata;`analyst;.pm.plainargs]
.pm.grantfunction[`.checkinputs.querypolicyfor;`analyst;.pm.plainargs]

/ The same entry points; querypolicy.csv gives this role longer ranges and
/ larger results on some tables.
.pm.addrole[`quant;"as analyst, with the role exceptions in querypolicy.csv"]
.pm.grantfunction[`.dataaccess.getdata;`quant;.pm.plainargs]
.pm.grantfunction[`.checkinputs.querypolicyfor;`quant;.pm.plainargs]

/ The frontend's login for reading tables (#889). It may browse - read one
/ table under its query policy, through .uqf.browse (scripts/torqcode/gateway/
/ browse.q) - and see that policy, and nothing else: not getdata's raw
/ parameters, not .gw.syncexec, not a lambda.
.pm.addrole[`browser;"the frontend's table reads, through .uqf.browse, under querypolicy.csv"]
.pm.grantfunction[`.uqf.browse;`browser;.pm.plainargs]
.pm.grantfunction[`.checkinputs.querypolicyfor;`browser;.pm.plainargs]
