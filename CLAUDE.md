# Working in rook

Rook is a Rails-free compute gem. Parity work checks it against real CRS on an RPMS twin.

## Checks

- `bundle exec rubocop`, `bundle exec rake test`, `bundle exec cucumber --tags "not @wip"`:
  the same jobs CI runs as `lint` and `test`. `scan` is the private-boundary guard.
- Synthetic data only: no real people, clinics, tribes or identifiers anywhere, including
  fixtures, feature files, commit messages and PR text.

## The CRS twin (parity runs)

The twin is the pinned openrpms release that rpms-rpc's `bin/cloud_rpms` starts. In a cloud
session:

1. Clone rpms-rpc and lakeraven-ehr beside this repo, under `/home/user` (`bin/cloud_rpms` reads
   `../lakeraven-ehr/compose.yml`).
2. Run `/home/user/rpms-rpc/bin/cloud_rpms up` as its own Bash call (`PINNED=1` in front for the
   lock pin). The container is `rpms-rpc-rpms-1`.
3. After `cloud_rpms up`, get the container's address with
   `docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' rpms-rpc-rpms-1`.
   `localhost` and `127.0.0.1` reach only the published CIA port 9100, not BMX on 9101, so they
   do not work. Live tests need `ROOK_RPMS_HOST` (that address), the six persona codes, and
   `VISTA_RPC_ENV=development` (rpms-rpc refuses the development provider pair without it).
   Published openrpms demo pairs: registration `PREG123` / `PREG123!!`, provider `PROV123` /
   `PROV123!!`, operator `SYS123` / `RPMS.000`. Optional `ROOK_RPMS_CIA_PORT` and
   `ROOK_RPMS_BMX_PORT` default to 9100 and 9101. `ROOK_CRS_TWIN_CMD` alone turns nothing on.
   A run with only some of the variables fails, naming each missing one. With none set the live
   tests skip, and a skip is not a pass.
   `ROOK_RPMS_HOST=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' rpms-rpc-rpms-1) ROOK_RPMS_REGISTRATION_ACCESS=PREG123 ROOK_RPMS_REGISTRATION_VERIFY='PREG123!!' ROOK_RPMS_PROVIDER_ACCESS=PROV123 ROOK_RPMS_PROVIDER_VERIFY='PROV123!!' ROOK_RPMS_OPERATOR_ACCESS=SYS123 ROOK_RPMS_OPERATOR_VERIFY='RPMS.000' VISTA_RPC_ENV=development ROOK_CRS_TWIN_IMAGE=$(docker inspect -f '{{.Config.Image}}' rpms-rpc-rpms-1) bundle exec cucumber features/harness`
   `ROOK_RPMS_HOST=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' rpms-rpc-rpms-1) ROOK_RPMS_REGISTRATION_ACCESS=PREG123 ROOK_RPMS_REGISTRATION_VERIFY='PREG123!!' ROOK_RPMS_PROVIDER_ACCESS=PROV123 ROOK_RPMS_PROVIDER_VERIFY='PROV123!!' ROOK_RPMS_OPERATOR_ACCESS=SYS123 ROOK_RPMS_OPERATOR_VERIFY='RPMS.000' VISTA_RPC_ENV=development bundle exec rake test`
   Record the CRS golden master with those variables plus the twin image:
   `ROOK_RPMS_HOST=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' rpms-rpc-rpms-1) ROOK_RPMS_REGISTRATION_ACCESS=PREG123 ROOK_RPMS_REGISTRATION_VERIFY='PREG123!!' ROOK_RPMS_PROVIDER_ACCESS=PROV123 ROOK_RPMS_PROVIDER_VERIFY='PROV123!!' ROOK_RPMS_OPERATOR_ACCESS=SYS123 ROOK_RPMS_OPERATOR_VERIFY='RPMS.000' VISTA_RPC_ENV=development ROOK_CRS_TWIN_IMAGE=$(docker inspect -f '{{.Config.Image}}' rpms-rpc-rpms-1) bundle exec rake parity:record_golden`
   `features/parity` checks Rook against the BDD, not the twin, unless `DRIVER=crs` is set
   (which today reports pending), so a green `features/parity` run is not live evidence.
4. `/home/user/rpms-rpc/bin/cloud_rpms down` before you finish.

The twin is disposable and holds only synthetic patients.

## Factory seats

Start a seat only with `bin/seat <role> <brief-file>` as its own Bash call; the roles and
chains are documented in `bin/seat` and set in `etc/seats.conf`. `.claude/settings.json`
allows exactly those calls.
