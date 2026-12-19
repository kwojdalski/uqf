/ pmusers.q - who .pm lets do what, on a process that turns .pm on.
/ .
/ Only the gateway does (scripts/torqconfig/settings/gateway.q). There,
/ TorQ's handlers/permissions.q has already replaced .z.pw, .z.pg and .z.ps
/ and loaded TorQ's permissions/default.q - and this runs after it, because
/ torq.q loads KDBSERVCODE's handlers after KDBCODE's.
/ .
/ TWO KINDS OF LOGIN.
/ .
/ Everyone in the starter pack's access list - every process user, and
/ admin, which uqs and the frontend log in as - keeps exactly the access
/ they had before .pm was on: the administrator role, which grants every
/ function. TorQ's default.q gives most of them the narrow systemuser role
/ and knows nothing of several (metrics, sctp's segmentedtickerplant,
/ torquser), so leaving them to it would refuse calls the fleet makes today.
/ .
/ The users in <KDBSERVCONFIG>/permissions/<proctype>_users.csv get only the
/ role that file names - roles permissions/<proctype>.q defines, granted
/ the validated entry points and nothing else. That is the only place an
/ ordinary login comes from, and uqs adds the same users to this gateway's
/ access list (stack/runtime.py), so they can log in here and nowhere else.
/ .
/ TorQ reads permission files only from KDBCONFIG and KDBAPPCONFIG, so this
/ also loads KDBSERVCONFIG's.

\d .pm

/ Private: the user:password lines of an access list, as (user;password).
/ @eg .pm.accesslogins hsym`$"lib/torq-finance-starter-pack/appconfig/passwords/accesslist.txt"
accesslogins:{[path]
    entries:entries where 0<count each entries:trim read0 path;
    / a line with no colon, or nothing after it, would be a user with an empty password, and administrator at that
    bad:where not {i:x?":"; (i>0) and i<count[x]-1} each entries;
    if[count bad; '"pmusers: access list entry ",(string 1+first bad)," has no user, : or password - refused, it would be a user with an empty password"];
    {i:x?":";(`$i#x;(i+1)_x)} each entries}

/ Private: the ordinary users and their roles.
policylogins:{[path] ("S*S";enlist",")0:path}

/ Give each process and operator login the administrator role, and each
/ ordinary user its own role. An ordinary user is never also made an
/ administrator, even if the access list names them too.
/ @param logins (user;password) pairs from the access list
/ @param policy user, password and role, from <proctype>_users.csv
setupusers:{[logins;policy]
    / Messages arriving on handles this process opened - a backend's
    / .gw.addserverresult - never pass .z.pw, and arrive as the blank user or
    / this process's own. Neither can log in: neither is in the access list.
    / First, so a refused users file still leaves backend replies working.
    .pm.assignrole[`;`administrator];
    if[not .z.u in key .pm.user;.pm.adduser[.z.u;`local;`md5;md5 string first -1?0Ng]];
    .pm.assignrole[.z.u;`administrator];
    / A blank line reads as an all-null row, not a user (#2590).
    policy:select from policy where not null user;
    / Before anyone is added: assignrole throwing partway would leave every
    / user after the bad row out.
    if[count bad:select from policy where not role in exec name from .pm.roleinfo;
        '"pmusers: no such role - ",", "sv string[bad`user],'" (",/:string[bad`role],\:")"];
    logins:logins where not logins[;0] in policy`user;
    {[u;p] .pm.adduser[u;`local;`md5;md5 p];.pm.assignrole[u;`administrator]}.' logins;
    / default.q has already given many names roles and groups of its own -
    / admin is trusted, feed may call exit - so an ordinary user named like
    / one is stripped of them first, keeping only the role the file names (#2591).
    / A delete rather than unassignrole and removefromgroup, whose row drop
    / PeachQ refuses with 'type.
    {[u;p;r]
        delete from `.pm.userrole where user=u;
        delete from `.pm.usergroup where user=u;
        .pm.adduser[u;`local;`md5;md5 p];.pm.assignrole[u;r]}'[policy`user;policy`password;policy`role];
    }

/ Not where the site authenticates its own way (UQF_SITE_AUTH, #1847): its
/ .pm users and roles are its own, and it has no starter-pack access list.
if[@[value;`.pm.enabled;0b] and not (enlist"1")~getenv`UQF_SITE_AUTH;
    .proc.loadconfig[getenv[`KDBSERVCONFIG],"/permissions/";] each `default,.proc.proctype,.proc.procname;
    userspath:hsym`$getenv[`KDBSERVCONFIG],"/permissions/",string[.proc.proctype],"_users.csv";
    setupusers[
        accesslogins hsym`$getenv[`KDBAPPCONFIG],"/passwords/accesslist.txt";
        $[()~key userspath;flip`user`password`role!(`symbol$();();`symbol$());policylogins[userspath]]];
    .lg.o[`pmusers;"permissions on: ",string[count .pm.user]," users, roles ",", "sv string exec distinct role from .pm.userrole]]

\d .
