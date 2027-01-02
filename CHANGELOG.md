# Changelog

All notable changes to this project will be documented in this file.

## [1.4.0](https://github.com/DevSecNinja/truenas-apps/compare/v1.3.0...v1.4.0) (2027-01-02)


### Features

* **adguard:** add a reusable DNS diagnostics script ([#1530](https://github.com/DevSecNinja/truenas-apps/issues/1530)) ([3d3a1c8](https://github.com/DevSecNinja/truenas-apps/commit/3d3a1c8a585e22b3c82ca454ede57abfa21077b7))
* **adguard:** add svlazorca A record ([#1736](https://github.com/DevSecNinja/truenas-apps/issues/1736)) ([14ec48a](https://github.com/DevSecNinja/truenas-apps/commit/14ec48ab5eb712fa8dfb90f18c0e6633694c0c57))
* **adguard:** tune Unbound caching and access, fix plex.direct, refresh lists every 12 h ([#1491](https://github.com/DevSecNinja/truenas-apps/issues/1491)) ([9ac6657](https://github.com/DevSecNinja/truenas-apps/commit/9ac6657d9ae0ab5b0aa922c03eac40f64b7832f3))
* **airtrail:** add AirTrail flight log for TREK ([#1397](https://github.com/DevSecNinja/truenas-apps/issues/1397)) ([71f20db](https://github.com/DevSecNinja/truenas-apps/commit/71f20dbd540b1ad3375178b3116ec3816dcfe2e1))
* **airtrail:** expose AirTrail's MCP server to Copilot app agents ([#1448](https://github.com/DevSecNinja/truenas-apps/issues/1448)) ([bd4f172](https://github.com/DevSecNinja/truenas-apps/commit/bd4f172c3c3115a5f1a9adbceab61be1720d1fcb))
* **alloy:** keep the Grafana Cloud-trimmed metric series on svlnas ([#1600](https://github.com/DevSecNinja/truenas-apps/issues/1600)) ([e61e7ac](https://github.com/DevSecNinja/truenas-apps/commit/e61e7ac06bef806cfd933ba2715995ef435d7a26))
* **alloy:** remove Alloy and every Grafana Cloud data flow ([#1769](https://github.com/DevSecNinja/truenas-apps/issues/1769)) ([46a4712](https://github.com/DevSecNinja/truenas-apps/commit/46a4712fc90e686f374228bc5c1f1f25adc29945))
* **alloy:** stop running Alloy on svlnas ([#1766](https://github.com/DevSecNinja/truenas-apps/issues/1766)) ([fb06eef](https://github.com/DevSecNinja/truenas-apps/commit/fb06eef5497e1f7feb882d771cc31778c7f39cac))
* **alloy:** write svlnas metrics to the local VictoriaMetrics ([#1559](https://github.com/DevSecNinja/truenas-apps/issues/1559)) ([e4c4ec5](https://github.com/DevSecNinja/truenas-apps/commit/e4c4ec504a8224b2ac95513d67713625f4729858))
* **backup:** adopt db-backup 5.2.0 with post-quantum AGE recipients ([#1555](https://github.com/DevSecNinja/truenas-apps/issues/1555)) ([956c782](https://github.com/DevSecNinja/truenas-apps/commit/956c7821797e7fc4b5228fa198c655e3eb0ed875))
* **ci:** scan the application binaries inside dhi.io images ([#1695](https://github.com/DevSecNinja/truenas-apps/issues/1695)) ([714ca40](https://github.com/DevSecNinja/truenas-apps/commit/714ca404f5ef73cbfd39466ed40146a65b1cc3c9))
* **dawarich:** add Pocket ID sign-in and fix 429s on JS assets ([#1391](https://github.com/DevSecNinja/truenas-apps/issues/1391)) ([e4e1710](https://github.com/DevSecNinja/truenas-apps/commit/e4e17109a95fad667d6c4e1057226efde645bd42))
* **dawarich:** import TREK trips through the internal API gateway ([#1401](https://github.com/DevSecNinja/truenas-apps/issues/1401)) ([2a40caa](https://github.com/DevSecNinja/truenas-apps/commit/2a40caa2cb68cadc5fcf6f012bbcddaf14e903a9))
* **dccd:** clean up unused locally built images and the build cache ([#1598](https://github.com/DevSecNinja/truenas-apps/issues/1598)) ([ab5e107](https://github.com/DevSecNinja/truenas-apps/commit/ab5e107ccfe678b87367f9ab7b08053e6ef4ede4))
* **dccd:** log the applied commit per run and show it in Dozzle ([#1550](https://github.com/DevSecNinja/truenas-apps/issues/1550)) ([d9a84c5](https://github.com/DevSecNinja/truenas-apps/commit/d9a84c514a0d1f413417052f788d7043848fb916))
* **dccd:** remove containers of services deleted from an app's Compose file ([#1674](https://github.com/DevSecNinja/truenas-apps/issues/1674)) ([dd4aad9](https://github.com/DevSecNinja/truenas-apps/commit/dd4aad94e6db52f9fffc49b536a23cf05c293be1))
* **dccd:** remove unused pulled images and keep a rollback copy ([#1675](https://github.com/DevSecNinja/truenas-apps/issues/1675)) ([ca2aa6e](https://github.com/DevSecNinja/truenas-apps/commit/ca2aa6e7ed4075fc40ef92bf6050ef055599c521))
* **dccd:** run per-app backup-check hooks with -B ([#1148](https://github.com/DevSecNinja/truenas-apps/issues/1148)) ([78d9210](https://github.com/DevSecNinja/truenas-apps/commit/78d92106ea33684b73ee0a89d2fc3ce7b1d789cd))
* **dozzle:** expose the MCP server to Copilot app agents ([#1359](https://github.com/DevSecNinja/truenas-apps/issues/1359)) ([1c3dcdf](https://github.com/DevSecNinja/truenas-apps/commit/1c3dcdf3b84f1293b2e93d3faa1aa5fb2f07672f))
* **dozzle:** sign in with Pocket ID and add an inner MCP bearer ([#1412](https://github.com/DevSecNinja/truenas-apps/issues/1412)) ([29a6ca3](https://github.com/DevSecNinja/truenas-apps/commit/29a6ca3f2c643dfbe2c5f242a202850e1faa079f))
* **echo-server:** decode bearer JWTs from the Authorization header ([#1650](https://github.com/DevSecNinja/truenas-apps/issues/1650)) ([b628f9c](https://github.com/DevSecNinja/truenas-apps/commit/b628f9c7d00383ef7992d8d2b439a72c8d7702c2))
* **excalidraw:** switch to the self-built image from excalidraw-image ([#1583](https://github.com/DevSecNinja/truenas-apps/issues/1583)) ([e9c563f](https://github.com/DevSecNinja/truenas-apps/commit/e9c563f1dbedd64f25fc55bdef072f71a46ffbd3))
* **gatus:** alert when svlnas logs uncorrectable ECC errors ([#1688](https://github.com/DevSecNinja/truenas-apps/issues/1688)) ([96a53a8](https://github.com/DevSecNinja/truenas-apps/commit/96a53a892344bd196bcf0eb0371b7dfe478ec500))
* **gatus:** alert when TrueNAS syslog stops arriving ([#1644](https://github.com/DevSecNinja/truenas-apps/issues/1644)) ([74be630](https://github.com/DevSecNinja/truenas-apps/commit/74be630d14d6b0ae0244f40646ef564935ed22f0))
* **homepage:** improve icon contrast, group headings and bookmark logos ([#1311](https://github.com/DevSecNinja/truenas-apps/issues/1311)) ([6c9291b](https://github.com/DevSecNinja/truenas-apps/commit/6c9291b0a3c5337c95dbba0600af35c305b8f666))
* **homepage:** use project logos for service icons ([#1284](https://github.com/DevSecNinja/truenas-apps/issues/1284)) ([c25c6b1](https://github.com/DevSecNinja/truenas-apps/commit/c25c6b142801483da1b2fc9ffc51f4a8bcea1fdc))
* **image-security:** apply Docker Hardened Images VEX in the Trivy image scan ([#1312](https://github.com/DevSecNinja/truenas-apps/issues/1312)) ([353046d](https://github.com/DevSecNinja/truenas-apps/commit/353046d97f098d347772de56c19341ff60dc14e9))
* **image-security:** rank image findings by exposure-based likelihood ([#1405](https://github.com/DevSecNinja/truenas-apps/issues/1405)) ([aabfb82](https://github.com/DevSecNinja/truenas-apps/commit/aabfb82ba9f213087c28ab41f587e5b093f86eba))
* **immich:** add role sync, security headers, schema check and integrity checks ([#1330](https://github.com/DevSecNinja/truenas-apps/issues/1330)) ([6d63734](https://github.com/DevSecNinja/truenas-apps/commit/6d63734cd0057af478d0e2e93168ab397d1243d7))
* **immich:** restrict container egress via per-service proxies ([#1169](https://github.com/DevSecNinja/truenas-apps/issues/1169)) ([2b3e09e](https://github.com/DevSecNinja/truenas-apps/commit/2b3e09e0bc865c942da51751413cad4dcd435bd1))
* **jwt-gate:** add the jwt-gate ForwardAuth validator for MCP routes ([#1618](https://github.com/DevSecNinja/truenas-apps/issues/1618)) ([a56f4db](https://github.com/DevSecNinja/truenas-apps/commit/a56f4db8b643ba6b85cf98ab394104042c268baf))
* **karakeep,postgres-exporter:** restrict sign-in origins and drop exporter self-metrics ([#1308](https://github.com/DevSecNinja/truenas-apps/issues/1308)) ([1d6a95e](https://github.com/DevSecNinja/truenas-apps/commit/1d6a95ec1bb12d3a8742167a3558503fbabfdc80))
* **mosquitto:** require authentication and per-user ACLs ([#1580](https://github.com/DevSecNinja/truenas-apps/issues/1580)) ([fdac941](https://github.com/DevSecNinja/truenas-apps/commit/fdac94166c4f8e4089437fdb64cad6ef803b76d4))
* **open-archiver:** remove the Open Archiver candidate stack ([#1826](https://github.com/DevSecNinja/truenas-apps/issues/1826)) ([c543f8a](https://github.com/DevSecNinja/truenas-apps/commit/c543f8a2a7e9359cdfe07009110a05a8ac6118cc))
* **openclaw:** add encrypted native backup archives for SQLite state ([#1136](https://github.com/DevSecNinja/truenas-apps/issues/1136)) ([aee7537](https://github.com/DevSecNinja/truenas-apps/commit/aee75378dfa243374f9c4d7a69dd7c291715d7b6))
* **openclaw:** add Home Assistant agent profile rollout ([#1201](https://github.com/DevSecNinja/truenas-apps/issues/1201)) ([030caf1](https://github.com/DevSecNinja/truenas-apps/commit/030caf10e457906c3335da06d08ffd24f6e1fde3))
* **openclaw:** add mobile endpoint for the iOS app ([#1130](https://github.com/DevSecNinja/truenas-apps/issues/1130)) ([9b0677a](https://github.com/DevSecNinja/truenas-apps/commit/9b0677abeb45245f0bfab7b07b2323f88933d330))
* **openclaw:** add read-only Home Assistant access over a dedicated network ([#1159](https://github.com/DevSecNinja/truenas-apps/issues/1159)) ([b01c209](https://github.com/DevSecNinja/truenas-apps/commit/b01c209f0a239e7b21b0885054464de333eb1e29))
* **openclaw:** add read-only Karakeep MCP access ([#1272](https://github.com/DevSecNinja/truenas-apps/issues/1272)) ([818719b](https://github.com/DevSecNinja/truenas-apps/commit/818719b94f3b50f1ca8121a7534853df2dfaffca))
* **openclaw:** bundle the Home Assistant logo and use Karakeep's dark-mode glyph ([#1755](https://github.com/DevSecNinja/truenas-apps/issues/1755)) ([a91ad2d](https://github.com/DevSecNinja/truenas-apps/commit/a91ad2dd36b937147b2e52ed6375b14c095024a4))
* **openclaw:** finish setup with GitHub Copilot as default provider ([#1116](https://github.com/DevSecNinja/truenas-apps/issues/1116)) ([39da614](https://github.com/DevSecNinja/truenas-apps/commit/39da614d8d24a2709aee06fff35ad518a09f4af7))
* **openclaw:** manage agents and MCP servers as tracked config ([#1739](https://github.com/DevSecNinja/truenas-apps/issues/1739)) ([82452ef](https://github.com/DevSecNinja/truenas-apps/commit/82452efdf287dd97fc0cca5779309eecaf332a01))
* **openclaw:** personalize the integration agents from tracked config ([#1747](https://github.com/DevSecNinja/truenas-apps/issues/1747)) ([ddb9a09](https://github.com/DevSecNinja/truenas-apps/commit/ddb9a09902e10cb2a42182756a80c837bf5631a6))
* **openclaw:** read TREK trips and flights through a read-only MCP machine client ([#1733](https://github.com/DevSecNinja/truenas-apps/issues/1733)) ([26dc60b](https://github.com/DevSecNinja/truenas-apps/commit/26dc60ba6dc33139d82596baf97be6d33b8496b9))
* **openclaw:** replace gateway token with trusted-proxy auth from forward-auth identity ([#1160](https://github.com/DevSecNinja/truenas-apps/issues/1160)) ([ea3f173](https://github.com/DevSecNinja/truenas-apps/commit/ea3f1730d2c5e076bd487f779b65ba553babb014))
* **renovate-agent:** add the issue labels ([#1804](https://github.com/DevSecNinja/truenas-apps/issues/1804)) ([1ac2c21](https://github.com/DevSecNinja/truenas-apps/commit/1ac2c21e5e836453081439a8f1ecb0bccaa22785))
* **renovate:** freeze dhi.io update candidates while they soak ([#1698](https://github.com/DevSecNinja/truenas-apps/issues/1698)) ([1ee3280](https://github.com/DevSecNinja/truenas-apps/commit/1ee3280505b8488593813b616e2c4c54577acc0c))
* **scripts:** add read-only nightly TrueNAS health report ([#1899](https://github.com/DevSecNinja/truenas-apps/issues/1899)) ([d652091](https://github.com/DevSecNinja/truenas-apps/commit/d65209123c3d5fe3a336869fbe0ed4c5cc9d3706))
* **scripts:** add read-only storage report for ZFS pools ([#1893](https://github.com/DevSecNinja/truenas-apps/issues/1893)) ([3a75f87](https://github.com/DevSecNinja/truenas-apps/commit/3a75f879bc5330f8da9c2624b93eda81c7263c34))
* **scripts:** add truenas-destroy-app helper ([#1125](https://github.com/DevSecNinja/truenas-apps/issues/1125)) ([c413795](https://github.com/DevSecNinja/truenas-apps/commit/c413795094b0bb5ee1efe054aac10513bae22fae))
* **traefik-forward-auth:** offer Pocket ID as a login option alongside Entra ID ([#1129](https://github.com/DevSecNinja/truenas-apps/issues/1129)) ([0341e15](https://github.com/DevSecNinja/truenas-apps/commit/0341e15c581fc8f4c7ecf1c3367f1cdf2cc17ba1))
* **traefik-forward-auth:** show Home Lab as the sign-in portal name ([#1464](https://github.com/DevSecNinja/truenas-apps/issues/1464)) ([71e4acf](https://github.com/DevSecNinja/truenas-apps/commit/71e4acfb559ef91a5216a33007de3630155b0b4c))
* **traefik:** restrict forward auth to DOMAINNAME and drop aliased headers ([#1335](https://github.com/DevSecNinja/truenas-apps/issues/1335)) ([afedd50](https://github.com/DevSecNinja/truenas-apps/commit/afedd504dbc5fc11be941133b28e8337b5444622))
* **trek-export:** keep an organized TREK trip export with the DCCD backups ([#1337](https://github.com/DevSecNinja/truenas-apps/issues/1337)) ([75e19ce](https://github.com/DevSecNinja/truenas-apps/commit/75e19cef81e279ae8ec3f72bb11ea9c76d4750d3))
* **trek:** add TREK 5.3.0 with native Pocket ID sign-in ([#954](https://github.com/DevSecNinja/truenas-apps/issues/954)) ([3216d80](https://github.com/DevSecNinja/truenas-apps/commit/3216d8065f8e00f7a43fb46c87ac8704b23e1e05))
* **trek:** let TREK read Immich through the internal API gateway ([#1424](https://github.com/DevSecNinja/truenas-apps/issues/1424)) ([bc86e11](https://github.com/DevSecNinja/truenas-apps/commit/bc86e11cb28c6f48dae55aa5b909310480ff1631))
* **trek:** read Dawarich through an internal API gateway ([#1278](https://github.com/DevSecNinja/truenas-apps/issues/1278)) ([2c3716b](https://github.com/DevSecNinja/truenas-apps/commit/2c3716be3abb26a88dcd245bf28536d541b9f199))
* **trek:** use the official TREK logo on the dashboard ([#1274](https://github.com/DevSecNinja/truenas-apps/issues/1274)) ([549cc08](https://github.com/DevSecNinja/truenas-apps/commit/549cc085812748a2aca04e7209c1b9a2caf05dca))
* **truenas-health:** log spin-up, load-cycle and power-cycle counters ([#1966](https://github.com/DevSecNinja/truenas-apps/issues/1966)) ([93efa19](https://github.com/DevSecNinja/truenas-apps/commit/93efa190ca63b634032390606e0896fe9230d7c3))
* **truenas-health:** log why a failed task failed ([#1938](https://github.com/DevSecNinja/truenas-apps/issues/1938)) ([5845f02](https://github.com/DevSecNinja/truenas-apps/commit/5845f028998ce9f65ea5bd1c660518589590c950))
* **vector:** export pipeline metrics ([#1785](https://github.com/DevSecNinja/truenas-apps/issues/1785)) ([7fa7504](https://github.com/DevSecNinja/truenas-apps/commit/7fa75045a8468734776c3f50be4006453ec8947a))
* **vector:** ship svlnas Docker logs to VictoriaLogs with Vector ([#1606](https://github.com/DevSecNinja/truenas-apps/issues/1606)) ([35819fe](https://github.com/DevSecNinja/truenas-apps/commit/35819fede960dd21c3258c27e340f0229072f8fd))
* **vector:** ship the svlnas journal to VictoriaLogs with Vector ([#1610](https://github.com/DevSecNinja/truenas-apps/issues/1610)) ([7523170](https://github.com/DevSecNinja/truenas-apps/commit/7523170cefee9d6add85ccc03b8df66bbc3577b4))
* **vector:** ship TrueNAS middleware and audit logs to VictoriaLogs ([#1635](https://github.com/DevSecNinja/truenas-apps/issues/1635)) ([2305a2e](https://github.com/DevSecNinja/truenas-apps/commit/2305a2e34c76e7d20c6b6b942a7f565fe12911ca))
* **vector:** store TrueNAS audit records as allowlisted fields only ([#1649](https://github.com/DevSecNinja/truenas-apps/issues/1649)) ([bb7e475](https://github.com/DevSecNinja/truenas-apps/commit/bb7e475002512d465d8c731ae7589393a91125d1))
* **victoria:** add read-only VictoriaMetrics and VictoriaLogs MCP servers ([#1619](https://github.com/DevSecNinja/truenas-apps/issues/1619)) ([8906e80](https://github.com/DevSecNinja/truenas-apps/commit/8906e805bbeb0a8417fb1fa431af20dc32a8586e))
* **victoria:** add VictoriaMetrics and VictoriaLogs on svlnas ([#1543](https://github.com/DevSecNinja/truenas-apps/issues/1543)) ([94a7d69](https://github.com/DevSecNinja/truenas-apps/commit/94a7d69f1457712648ffceb8887099ddb90ded49))
* **victoria:** turn the stores read-only with 50 GiB left on the pool ([#1682](https://github.com/DevSecNinja/truenas-apps/issues/1682)) ([f887935](https://github.com/DevSecNinja/truenas-apps/commit/f88793507044e25fbbf8d16c18f45221b1a7c0f6))
* **vmagent:** scrape Gatus metrics ([#1784](https://github.com/DevSecNinja/truenas-apps/issues/1784)) ([9af557a](https://github.com/DevSecNinja/truenas-apps/commit/9af557a0bf3d25b6d3a47dc0bda1be7f7d90bc34))
* **vmagent:** scrape svlnas metrics with vmagent and node_exporter ([#1622](https://github.com/DevSecNinja/truenas-apps/issues/1622)) ([3aa9e91](https://github.com/DevSecNinja/truenas-apps/commit/3aa9e910f8f567e0d33cb35503f563727007bbe1))
* **warehouse:** add generic one-shot loader with the TripIt source ([#1356](https://github.com/DevSecNinja/truenas-apps/issues/1356)) ([dd4315d](https://github.com/DevSecNinja/truenas-apps/commit/dd4315d435cdc7b3eee008b686d124f568e675a4))
* **warehouse:** add personal data warehouse Postgres stack ([#1342](https://github.com/DevSecNinja/truenas-apps/issues/1342)) ([ddc852e](https://github.com/DevSecNinja/truenas-apps/commit/ddc852eb450ea4da42f9d3b4a2f3d4af7bb62041))
* **warehouse:** add the certifications source ([#1670](https://github.com/DevSecNinja/truenas-apps/issues/1670)) ([82c6a72](https://github.com/DevSecNinja/truenas-apps/commit/82c6a72bb037269b5e4e56dfe6d2b1d22ffa3177))
* **warehouse:** add the Untappd check-in source ([#1427](https://github.com/DevSecNinja/truenas-apps/issues/1427)) ([c8cfba9](https://github.com/DevSecNinja/truenas-apps/commit/c8cfba91319b7b8c2d878078c4f721d2aa4525cf))


### Bug Fixes

* **adguard:** chown only mismatched paths and fail on errors in the init containers ([#1781](https://github.com/DevSecNinja/truenas-apps/issues/1781)) ([1a15ae2](https://github.com/DevSecNinja/truenas-apps/commit/1a15ae229476e8b4c3468f77abd64a37bd780c15))
* **adguard:** exempt missing public subdomains from split-horizon zone ([#1903](https://github.com/DevSecNinja/truenas-apps/issues/1903)) ([335a90f](https://github.com/DevSecNinja/truenas-apps/commit/335a90f9a1f44fe7ac9b13b05fa0ed9b9f3c9c8c))
* **adguard:** use the reason query-log filter and document the v1 rollback ([#1849](https://github.com/DevSecNinja/truenas-apps/issues/1849)) ([b2d115a](https://github.com/DevSecNinja/truenas-apps/commit/b2d115a9a263e44f0601c3a27c451584047beda9))
* **airtrail:** allow OpenFreeMap through the egress proxy and log denials ([#1445](https://github.com/DevSecNinja/truenas-apps/issues/1445)) ([a90a89d](https://github.com/DevSecNinja/truenas-apps/commit/a90a89dc06f129d57a1f1ac60d8e6752a3e7de0c))
* **airtrail:** give AirTrail a CSP that lets the globe load its tiles ([#1453](https://github.com/DevSecNinja/truenas-apps/issues/1453)) ([961dc6b](https://github.com/DevSecNinja/truenas-apps/commit/961dc6b66a8dc9e35e1052b6ac4babc54f5050d8))
* **airtrail:** give the Squid egress proxy 256m so it is not OOM-killed ([#1440](https://github.com/DevSecNinja/truenas-apps/issues/1440)) ([2342e7e](https://github.com/DevSecNinja/truenas-apps/commit/2342e7e94553de02643337e17d0fa434338169d4))
* **airtrail:** keep the proxy healthcheck out of the denial log ([#1452](https://github.com/DevSecNinja/truenas-apps/issues/1452)) ([656f761](https://github.com/DevSecNinja/truenas-apps/commit/656f761378c15915bc3f372c4b3edcf71a86a91e))
* **airtrail:** loosen the browser rate limit and allow same-origin geolocation ([#1455](https://github.com/DevSecNinja/truenas-apps/issues/1455)) ([c342ac5](https://github.com/DevSecNinja/truenas-apps/commit/c342ac5e5d0ffbb5f0acbaff1f916f25d25ff395))
* **aliases:** make dps-bad list every container needing attention ([#1392](https://github.com/DevSecNinja/truenas-apps/issues/1392)) ([4d870c6](https://github.com/DevSecNinja/truenas-apps/commit/4d870c6335574eb6c6837443abe441951e39c417))
* **alloy,dozzle,esphome:** restore proxy log reads and gate the Device Builder ([#1318](https://github.com/DevSecNinja/truenas-apps/issues/1318)) ([2e08cff](https://github.com/DevSecNinja/truenas-apps/commit/2e08cffd9bfe6c14fc23a6ef27fd9935f3552af0))
* **alloy:** drop the new collectors' health series on svlazext ([#1602](https://github.com/DevSecNinja/truenas-apps/issues/1602)) ([c83af63](https://github.com/DevSecNinja/truenas-apps/commit/c83af634c8bda19911da1d76c9351a15cfc2977f))
* **alloy:** keep warehouse logs out of Grafana Cloud ([#1527](https://github.com/DevSecNinja/truenas-apps/issues/1527)) ([22b00a3](https://github.com/DevSecNinja/truenas-apps/commit/22b00a370e17e25dc8096a65b0a993b646a1b409))
* **backup:** pin the age v1.4.0 checksum for the v5 restore test ([#1478](https://github.com/DevSecNinja/truenas-apps/issues/1478)) ([ee45820](https://github.com/DevSecNinja/truenas-apps/commit/ee458200fd8b58b900862091ceef85c12919debd))
* **bats:** harden the parallel CI runner and the OpenClaw TERM test ([#1467](https://github.com/DevSecNinja/truenas-apps/issues/1467)) ([2fc6533](https://github.com/DevSecNinja/truenas-apps/commit/2fc65331870f995d0a70c3e1d0122bbd4e6fb2b4))
* **bitwarden:** mount vault data read-write so idle backups succeed ([#1639](https://github.com/DevSecNinja/truenas-apps/issues/1639)) ([5ac4772](https://github.com/DevSecNinja/truenas-apps/commit/5ac477222d85cdfadb15f21906e2a84854e83670))
* **ci:** align MongoDB versions with UniFi and diagnose readiness failures ([#1250](https://github.com/DevSecNinja/truenas-apps/issues/1250)) ([328ef11](https://github.com/DevSecNinja/truenas-apps/commit/328ef11b204bbd738e5d7ed3939224385fcd3713))
* **ci:** authenticate the DHI VEX download and retry rate-limited scans ([#1723](https://github.com/DevSecNinja/truenas-apps/issues/1723)) ([2a20fe7](https://github.com/DevSecNinja/truenas-apps/commit/2a20fe70000d8487b578025228753ecd1e80a2e9))
* **ci:** drop the workflow-level write grant from config-sync ([#1181](https://github.com/DevSecNinja/truenas-apps/issues/1181)) ([59e8d80](https://github.com/DevSecNinja/truenas-apps/commit/59e8d804e5dc5ebe08a10be29e76cf5432ea598c))
* **cloudflared,adguard:** pin edge IP version and drop deprecated SNI key ([#1294](https://github.com/DevSecNinja/truenas-apps/issues/1294)) ([69608a6](https://github.com/DevSecNinja/truenas-apps/commit/69608a6c38cafd43639be1d626ed1f02a5c93283))
* **compose:** cut init and read-only filesystem log noise ([#1705](https://github.com/DevSecNinja/truenas-apps/issues/1705)) ([9691904](https://github.com/DevSecNinja/truenas-apps/commit/9691904699d289d703b20d75f242e8872702f3f4))
* **dawarich:** make every Docker network IPv4-only ([#1422](https://github.com/DevSecNinja/truenas-apps/issues/1422)) ([5eec5a6](https://github.com/DevSecNinja/truenas-apps/commit/5eec5a6ea4eb2cdb23dade62433da68e0545472a))
* **dccd:** keep config-hash labels in svlazext overrides ([#1390](https://github.com/DevSecNinja/truenas-apps/issues/1390)) ([7a66ce6](https://github.com/DevSecNinja/truenas-apps/commit/7a66ce6053dc9e3c389372598f13eb616f482514))
* **dccd:** keep secrets out of sudo audit logs ([#1505](https://github.com/DevSecNinja/truenas-apps/issues/1505)) ([7ff7769](https://github.com/DevSecNinja/truenas-apps/commit/7ff7769f5c6afab1141cbda65e4e548777b18ab2))
* **dccd:** keep the exit status when the Gatus EXIT trap returns non-zero ([#1576](https://github.com/DevSecNinja/truenas-apps/issues/1576)) ([3d5230b](https://github.com/DevSecNinja/truenas-apps/commit/3d5230b31aa4084f487c9075f8bb1ef372967574))
* **dccd:** reject unknown dccd-app names and deploy several apps in one run ([#1616](https://github.com/DevSecNinja/truenas-apps/issues/1616)) ([48097f0](https://github.com/DevSecNinja/truenas-apps/commit/48097f03a93961ee6e164e5d6a559836915061eb))
* **dccd:** retry apps whose external network is created later in the run ([#1433](https://github.com/DevSecNinja/truenas-apps/issues/1433)) ([b77074b](https://github.com/DevSecNinja/truenas-apps/commit/b77074b5bc51ba7e195dee5bfd72781222469b42))
* **dccd:** support multi-app helpers and log incoming commits ([#1171](https://github.com/DevSecNinja/truenas-apps/issues/1171)) ([ef9b69c](https://github.com/DevSecNinja/truenas-apps/commit/ef9b69cbad6edb85080fda5df15a075a9191c127))
* **deps:** update dependency @karakeep/mcp (0.35.0 ➔ 0.36.1) [automerge] ([#1431](https://github.com/DevSecNinja/truenas-apps/issues/1431)) ([a90deb0](https://github.com/DevSecNinja/truenas-apps/commit/a90deb0a49937feaddd9489bcb4b78adf1e9c69e))
* **dozzle:** keep the MCP header secret out of the Dozzle container ([#1925](https://github.com/DevSecNinja/truenas-apps/issues/1925)) ([3446082](https://github.com/DevSecNinja/truenas-apps/commit/344608226c9a571284bc07e4736ac7c063204f3f))
* **drawio:** use the image's curl healthcheck for v33 ([#1974](https://github.com/DevSecNinja/truenas-apps/issues/1974)) ([4b1b5e1](https://github.com/DevSecNinja/truenas-apps/commit/4b1b5e116c1fc223d7d7b88d6197cb0b531f8609))
* **gatus:** alert on the first failed CD run ([#1419](https://github.com/DevSecNinja/truenas-apps/issues/1419)) ([c2b0629](https://github.com/DevSecNinja/truenas-apps/commit/c2b062967a72125eb6c2d5c3a303c73514f9d651))
* **gatus:** pin gatus-sidecar build to a commit SHA ([#1151](https://github.com/DevSecNinja/truenas-apps/issues/1151)) ([ba738f4](https://github.com/DevSecNinja/truenas-apps/commit/ba738f4c00212ce288509f4495462fb742507c75))
* **gatus:** resolve internal-only hostnames and alert on routed services ([#1224](https://github.com/DevSecNinja/truenas-apps/issues/1224)) ([a882860](https://github.com/DevSecNinja/truenas-apps/commit/a882860b81a6d1cdd7c421f25254d32a1190d794))
* **gatus:** run the sidecar as 3103 and give it its output directory ([#1891](https://github.com/DevSecNinja/truenas-apps/issues/1891)) ([4346138](https://github.com/DevSecNinja/truenas-apps/commit/4346138c3033c982af70be198f741d1cd6655c70))
* **gatus:** serve only the status page, read API and CD push on gatus-rtr ([#1983](https://github.com/DevSecNinja/truenas-apps/issues/1983)) ([9f25e39](https://github.com/DevSecNinja/truenas-apps/commit/9f25e39d8efb04b2de811e30f3a6d767c50bb071))
* **home-assistant:** deprecate http configuration in configuration.yaml ([8d99a60](https://github.com/DevSecNinja/truenas-apps/commit/8d99a609afdbdf0ed3960dcf87862d7dfc053638))
* **home-assistant:** update to 2026.12.2 for the critical orjson fix ([#1232](https://github.com/DevSecNinja/truenas-apps/issues/1232)) ([a11d0f2](https://github.com/DevSecNinja/truenas-apps/commit/a11d0f2fcf31505a01bc781537ccb45d1ff3938a))
* **home-assistant:** use loose rate limit chain for frontend router ([#1165](https://github.com/DevSecNinja/truenas-apps/issues/1165)) ([f87cbd3](https://github.com/DevSecNinja/truenas-apps/commit/f87cbd346b630f8f6482d7f84cf13ea4d0c5f53d))
* **homepage,dozzle:** stop Homepage reading container env and allow Dozzle disk usage ([#1875](https://github.com/DevSecNinja/truenas-apps/issues/1875)) ([13949e0](https://github.com/DevSecNinja/truenas-apps/commit/13949e05a3b41d0343d763d362e3d03821738e49))
* **homepage:** collapse container stats on dashboard cards by default ([#1236](https://github.com/DevSecNinja/truenas-apps/issues/1236)) ([11f9113](https://github.com/DevSecNinja/truenas-apps/commit/11f9113736f9dda956d9442881fe3f3e0f8bb5a5))
* **host-init:** re-apply the Avahi fix after TrueNAS writes its config ([#1502](https://github.com/DevSecNinja/truenas-apps/issues/1502)) ([2689f20](https://github.com/DevSecNinja/truenas-apps/commit/2689f20115f986a8276bbc92af31e979c6a73e5b))
* **image-security:** scope the vector and AirTrail OS exceptions to their own image ([#1824](https://github.com/DevSecNinja/truenas-apps/issues/1824)) ([b9e74a9](https://github.com/DevSecNinja/truenas-apps/commit/b9e74a92fba3e2a1153665eef5f2187b4f47d8bf))
* **jwt-gate:** set trustForwardHeader and a response limit on ForwardAuth ([#1923](https://github.com/DevSecNinja/truenas-apps/issues/1923)) ([4a93088](https://github.com/DevSecNinja/truenas-apps/commit/4a930887b5e42dc29e9eec4c1ba2946e8669ee08))
* **lefthook:** run yamlfmt and yamllint on root-level YAML ([#1542](https://github.com/DevSecNinja/truenas-apps/issues/1542)) ([1b8095c](https://github.com/DevSecNinja/truenas-apps/commit/1b8095c798fde020a9b52967e99316fbf1ff10e6))
* **lefthook:** select dependent bats tests for shared helpers and compose files ([#1334](https://github.com/DevSecNinja/truenas-apps/issues/1334)) ([1285beb](https://github.com/DevSecNinja/truenas-apps/commit/1285beb1f67d12896c0692375b7238e5fc173879))
* **lefthook:** stage dprint fixes and cover root Markdown ([#1488](https://github.com/DevSecNinja/truenas-apps/issues/1488)) ([a7ca04c](https://github.com/DevSecNinja/truenas-apps/commit/a7ca04c62d82fbaff8c14cad1ad053e9661bcb8c))
* **matter-server:** stop logging every chowned path in matter-server-init ([#1780](https://github.com/DevSecNinja/truenas-apps/issues/1780)) ([9606eab](https://github.com/DevSecNinja/truenas-apps/commit/9606eab4cb4d2cb3525eec8cf8ff0cbf727fe53c))
* **openclaw:** chown only mismatched paths in openclaw-init ([#1778](https://github.com/DevSecNinja/truenas-apps/issues/1778)) ([f98d01e](https://github.com/DevSecNinja/truenas-apps/commit/f98d01e4534be5d72d3b32323e5f7acb6f065f45))
* **openclaw:** let init traverse mode 0700 data and stop masking chown errors ([#1119](https://github.com/DevSecNinja/truenas-apps/issues/1119)) ([5a7585d](https://github.com/DevSecNinja/truenas-apps/commit/5a7585d3511d56f54e6bfafc7e0f88abe2d940e3))
* **openclaw:** make /home/node traversable for UID 3127 ([#1123](https://github.com/DevSecNinja/truenas-apps/issues/1123)) ([ce3adc1](https://github.com/DevSecNinja/truenas-apps/commit/ce3adc17add5e4c23d6b98a04a43d05fa79061eb))
* **openclaw:** start only each integration agent's own MCP server ([#1750](https://github.com/DevSecNinja/truenas-apps/issues/1750)) ([0c56135](https://github.com/DevSecNinja/truenas-apps/commit/0c56135726dbef7e95b83609f511e9b845d18784))
* **plex:** chown only mismatched paths in plex-init ([#1779](https://github.com/DevSecNinja/truenas-apps/issues/1779)) ([dfa0eef](https://github.com/DevSecNinja/truenas-apps/commit/dfa0eef0f4f54a459d095cddb328781075b56a41))
* **pocket-id:** loosen the browser rate limit for the cold login load ([#1470](https://github.com/DevSecNinja/truenas-apps/issues/1470)) ([5e61906](https://github.com/DevSecNinja/truenas-apps/commit/5e6190610c4e6c069bf7929cf8801b8084141aa3))
* **renovate:** ignore the image-security test fixtures ([#1726](https://github.com/DevSecNinja/truenas-apps/issues/1726)) ([4264c09](https://github.com/DevSecNinja/truenas-apps/commit/4264c095a0ced8e5de68729887625bbc0af4203a))
* **renovate:** keep Meilisearch updates out of the weekly automerge group ([#1844](https://github.com/DevSecNinja/truenas-apps/issues/1844)) ([2aae1a2](https://github.com/DevSecNinja/truenas-apps/commit/2aae1a2ddb6fd542348cdc291165ee8c522885e2))
* **renovate:** let AirTrail's ungrouped postgres updates open a PR ([#1960](https://github.com/DevSecNinja/truenas-apps/issues/1960)) ([3b88774](https://github.com/DevSecNinja/truenas-apps/commit/3b8877449a50b94b7cc10a437eea6b3b4b0d514f))
* **renovate:** stop looking up the retired tiredofit/db-backup image ([#1113](https://github.com/DevSecNinja/truenas-apps/issues/1113)) ([1600568](https://github.com/DevSecNinja/truenas-apps/commit/1600568698a91ed6983f44c404e186e290111edf))
* **scripts:** handle the ATA self-test hours wrap and compare first and last counter readings ([#1900](https://github.com/DevSecNinja/truenas-apps/issues/1900)) ([e36681a](https://github.com/DevSecNinja/truenas-apps/commit/e36681a4eccc3a833f7777eb339f0f93c928a139))
* **scripts:** keep the shell lint clean under ShellCheck 0.12 ([#1480](https://github.com/DevSecNinja/truenas-apps/issues/1480)) ([1531f86](https://github.com/DevSecNinja/truenas-apps/commit/1531f86d283ebad95d41c1c90576058accf3770f))
* **security:** update changedetection.io to 0.71.4 and draw.io to 32.8.8 ([#1510](https://github.com/DevSecNinja/truenas-apps/issues/1510)) ([f0f0007](https://github.com/DevSecNinja/truenas-apps/commit/f0f00075e2d3fee9c77e9fe794fc543df033bebc))
* **squid:** match egress allowlists by hostname only ([#1951](https://github.com/DevSecNinja/truenas-apps/issues/1951)) ([e3ccba3](https://github.com/DevSecNinja/truenas-apps/commit/e3ccba3484e8e304ac9ad1b348201eee320ab62a))
* stop the egress-init log leak and fix Immich upload timeouts ([#1383](https://github.com/DevSecNinja/truenas-apps/issues/1383)) ([3c85933](https://github.com/DevSecNinja/truenas-apps/commit/3c859338a2e69936f3c492169dc7540af7290f5d))
* **traefik:** add post-quantum hybrid key exchange to the default TLS options ([#1757](https://github.com/DevSecNinja/truenas-apps/issues/1757)) ([ebefff2](https://github.com/DevSecNinja/truenas-apps/commit/ebefff2b7927295efb959973cdf0b0d8c515cae3))
* **traefik:** allow blob: images in the OpenClaw CSP for the agent avatars ([#1754](https://github.com/DevSecNinja/truenas-apps/issues/1754)) ([1f5b9ce](https://github.com/DevSecNinja/truenas-apps/commit/1f5b9ce149fa304c1c381455a5bfdfce12cc2e4b))
* **traefik:** drop query strings and Home Assistant webhook IDs from the access log ([#1700](https://github.com/DevSecNinja/truenas-apps/issues/1700)) ([7edb121](https://github.com/DevSecNinja/truenas-apps/commit/7edb1213e52df4c62a320c5a6896b011f04acac0))
* **traefik:** fix the metrics router race and harden request paths ([#1362](https://github.com/DevSecNinja/truenas-apps/issues/1362)) ([f00867b](https://github.com/DevSecNinja/truenas-apps/commit/f00867bfa278e361f8a30a6490d94ab1355b5746))
* **traefik:** pin the soaked DHI 3.7.21 rebuild with an exception for CVE-2026-97044 ([#1710](https://github.com/DevSecNinja/truenas-apps/issues/1710)) ([c6f9623](https://github.com/DevSecNinja/truenas-apps/commit/c6f962336d584369605aebf22248fa91677bedb6))
* **traefik:** scope monitoring routers to their Gatus health checks ([#1364](https://github.com/DevSecNinja/truenas-apps/issues/1364)) ([b24461b](https://github.com/DevSecNinja/truenas-apps/commit/b24461bfc434626062261f4876c8312208608607))
* **traefik:** strip client identity headers before forward-auth on every chain ([#1385](https://github.com/DevSecNinja/truenas-apps/issues/1385)) ([fa6efc5](https://github.com/DevSecNinja/truenas-apps/commit/fa6efc590d50347f6735b352ce6d4fce424a9aa1))
* **traefik:** use valid Permissions-Policy syntax in the headers middlewares ([#1457](https://github.com/DevSecNinja/truenas-apps/issues/1457)) ([5711b9e](https://github.com/DevSecNinja/truenas-apps/commit/5711b9e3ca4ac7e37f3a83e01b57336f5c8a51b4))
* **truenas-health:** pass jq programs through a file descriptor, not argv ([#1979](https://github.com/DevSecNinja/truenas-apps/issues/1979)) ([5187538](https://github.com/DevSecNinja/truenas-apps/commit/51875388825b88dba86bae855948ece2bd3cfdcd))
* **tubesync:** raise pids_limit to 300 for v0.19.4 workers ([#1741](https://github.com/DevSecNinja/truenas-apps/issues/1741)) ([ffe255a](https://github.com/DevSecNinja/truenas-apps/commit/ffe255a91f35031c2ce5dbb1804b843ec838cfe7))
* **unifi:** rewrite the iOS app's /api/users/self check to /api/self ([#1743](https://github.com/DevSecNinja/truenas-apps/issues/1743)) ([b71f154](https://github.com/DevSecNinja/truenas-apps/commit/b71f1540ed7951efb068c8983b7d6d229f631d03))
* **vector:** keep the journal unit and syslog identifier in separate fields ([#1637](https://github.com/DevSecNinja/truenas-apps/issues/1637)) ([16e442d](https://github.com/DevSecNinja/truenas-apps/commit/16e442ddc6f1c8c17eb6eabe80c263a719ba0d71))
* **vector:** redact secret-named JSON keys in TrueNAS audit syslog ([#1642](https://github.com/DevSecNinja/truenas-apps/issues/1642)) ([a335305](https://github.com/DevSecNinja/truenas-apps/commit/a335305ebb9b8bf0fe507485cf745d1091368413))
* **victoria:** route VMUI's /prometheus-prefixed read paths ([#1604](https://github.com/DevSecNinja/truenas-apps/issues/1604)) ([43a957a](https://github.com/DevSecNinja/truenas-apps/commit/43a957abb3969836c55b4525ad289b5860c05f0a))
* **victoria:** run the MCP servers stateless so the Copilot app's session-less requests are served ([#1762](https://github.com/DevSecNinja/truenas-apps/issues/1762)) ([bb46b4d](https://github.com/DevSecNinja/truenas-apps/commit/bb46b4d776abc2ea311ceffde6ac4e9019e719ae))
* **vmagent:** keep dynamic IPAM off the reserved frontend address ([#1634](https://github.com/DevSecNinja/truenas-apps/issues/1634)) ([603d810](https://github.com/DevSecNinja/truenas-apps/commit/603d810721e59193d376b29f33913f6ec798a5e6))
* **warehouse:** drop the postgres_warehouse scrape until the first deployment ([#1774](https://github.com/DevSecNinja/truenas-apps/issues/1774)) ([91ac3d1](https://github.com/DevSecNinja/truenas-apps/commit/91ac3d1c2b7071bc4f55192efcc41ddd58e7353b))


### Reverts

* **dccd:** log the applied commit per run and show it in Dozzle ([#1568](https://github.com/DevSecNinja/truenas-apps/issues/1568)) ([d9b38f4](https://github.com/DevSecNinja/truenas-apps/commit/d9b38f4b8ee4a6a667a7e1cf4e3ae4b61c6db7c6))

## [1.3.0](https://github.com/DevSecNinja/truenas-apps/compare/v1.2.0...v1.3.0) (2026-12-04)


### Features

* **tests:** add by-hand host tests with a db-backup v5 scenario ([#1095](https://github.com/DevSecNinja/truenas-apps/issues/1095)) ([70d72d3](https://github.com/DevSecNinja/truenas-apps/commit/70d72d3b225a40592771b6d4449a363c6536925b))


### Bug Fixes

* **ci:** keep image-scan alerts open on a failed scan, scan dhi.io images and name the image ([#1048](https://github.com/DevSecNinja/truenas-apps/issues/1048)) ([380903c](https://github.com/DevSecNinja/truenas-apps/commit/380903c13b075818d683cc4eb5e1824c6514d61f))
* **dccd:** never discover compose files under tests/ ([#1085](https://github.com/DevSecNinja/truenas-apps/issues/1085)) ([6ccc0d4](https://github.com/DevSecNinja/truenas-apps/commit/6ccc0d4107b6e94f54c23809cd72f21f220db523))

## [1.2.0](https://github.com/DevSecNinja/truenas-apps/compare/v1.1.0...v1.2.0) (2026-11-24)


### Features

* **dccd:** recognise nfrastack db-backup v5 completion logs ([#1057](https://github.com/DevSecNinja/truenas-apps/issues/1057)) ([69ad471](https://github.com/DevSecNinja/truenas-apps/commit/69ad47183f7ec50836ec536cc4dbcabc1485eae4))
* **dccd:** verify db-backup v5 artifacts without decrypting ([#1060](https://github.com/DevSecNinja/truenas-apps/issues/1060)) ([fb7e2f7](https://github.com/DevSecNinja/truenas-apps/commit/fb7e2f757ba0e10c8c91eacddaa0dd80282e7466))
* **karakeep:** add browserless bookmark stack ([#761](https://github.com/DevSecNinja/truenas-apps/issues/761)) ([b7a50d0](https://github.com/DevSecNinja/truenas-apps/commit/b7a50d0adfee6e33cb5375771cccd7300337d427))
* **karakeep:** add mobile proxy header bypass ([#764](https://github.com/DevSecNinja/truenas-apps/issues/764)) ([3a72889](https://github.com/DevSecNinja/truenas-apps/commit/3a728893fafbac30c84b5c8673576c6f9ff54495))
* **karakeep:** enable hardened Chrome crawling ([#765](https://github.com/DevSecNinja/truenas-apps/issues/765)) ([0f24d88](https://github.com/DevSecNinja/truenas-apps/commit/0f24d889721d86ac9469ef049630f28d258cdaf7))
* **memos:** add encrypted database backups ([#757](https://github.com/DevSecNinja/truenas-apps/issues/757)) ([5eb437d](https://github.com/DevSecNinja/truenas-apps/commit/5eb437d9a0c864ddd13fc3917f0713a3f41dc324))
* **memos:** add TrueNAS deployment ([#737](https://github.com/DevSecNinja/truenas-apps/issues/737)) ([6ac515a](https://github.com/DevSecNinja/truenas-apps/commit/6ac515a44a8e0eb73af15ba2e8c4204d376a8cfd))
* **open-archiver:** add hardened archive stack and recovery workflow ([#790](https://github.com/DevSecNinja/truenas-apps/issues/790)) ([c9cde62](https://github.com/DevSecNinja/truenas-apps/commit/c9cde6246f2c59a9aee493e37325006ab9116c1c))
* **pocket-id:** prepare v2.19.3 controlled post-merge pilot ([#949](https://github.com/DevSecNinja/truenas-apps/issues/949)) ([eafb883](https://github.com/DevSecNinja/truenas-apps/commit/eafb8839edce0e48fdd7b0bc0f7cf8dee5189903))
* **recovery:** add snapshot-protected app recovery and fix upgrade regressions ([#862](https://github.com/DevSecNinja/truenas-apps/issues/862)) ([736fca1](https://github.com/DevSecNinja/truenas-apps/commit/736fca1e5afd60b7888fb05199490caa9a7a1bd7))


### Bug Fixes

* **adguard:** increase memory headroom and stabilize hook setup ([#784](https://github.com/DevSecNinja/truenas-apps/issues/784)) ([c1a3edc](https://github.com/DevSecNinja/truenas-apps/commit/c1a3edcf6b1c000bb75a342ba52649fa0b291e32))
* **browser:** bound Chrome tasks and improve deployment diagnostics ([#774](https://github.com/DevSecNinja/truenas-apps/issues/774)) ([df9d20e](https://github.com/DevSecNinja/truenas-apps/commit/df9d20e8e0240da61a3da550f44e0acc4c743e28))
* **ci:** grant issues write to config sync workflow ([#975](https://github.com/DevSecNinja/truenas-apps/issues/975)) ([2d9667d](https://github.com/DevSecNinja/truenas-apps/commit/2d9667dad1b3188a3e0a5e27c64940c2f65e1828))
* **compose:** expose shared image pins to Renovate ([#857](https://github.com/DevSecNinja/truenas-apps/issues/857)) ([c6e963e](https://github.com/DevSecNinja/truenas-apps/commit/c6e963edb511333ce5cfe7921ea21bcf04a8004b))
* **dccd:** show recent backup ages in minutes ([#867](https://github.com/DevSecNinja/truenas-apps/issues/867)) ([fe0bda9](https://github.com/DevSecNinja/truenas-apps/commit/fe0bda93a5b953aa1b24466f8bfb7ce2b1c3400a))
* **karakeep:** restore Chrome connectivity and quiet health logs ([#766](https://github.com/DevSecNinja/truenas-apps/issues/766)) ([7896c6b](https://github.com/DevSecNinja/truenas-apps/commit/7896c6bddcf2ad4411dce711a4c1de49dc1cb425))
* **renovate:** allow update creation at any time ([#794](https://github.com/DevSecNinja/truenas-apps/issues/794)) ([cbe5b23](https://github.com/DevSecNinja/truenas-apps/commit/cbe5b23e7b67c114610fc0f0782581e6d615e8b4))
* **renovate:** expand frozen-candidate cooldown pilot ([#793](https://github.com/DevSecNinja/truenas-apps/issues/793)) ([787d8f1](https://github.com/DevSecNinja/truenas-apps/commit/787d8f16b08e48e693d1062bc6ce143c4cf46bf1))
* **renovate:** freeze Homepage updates during cooldown ([#759](https://github.com/DevSecNinja/truenas-apps/issues/759)) ([5634b68](https://github.com/DevSecNinja/truenas-apps/commit/5634b68018b96fabf4f40755f56b9c557482dbfd))
* **renovate:** keep dhi.io images tracked after DHI prunes their tag ([#1003](https://github.com/DevSecNinja/truenas-apps/issues/1003)) ([b96e2ac](https://github.com/DevSecNinja/truenas-apps/commit/b96e2ac63b892f69b07613d97c6f4368b21d1a34))
* **renovate:** raise concurrent update limit to 20 ([#806](https://github.com/DevSecNinja/truenas-apps/issues/806)) ([21ac8e8](https://github.com/DevSecNinja/truenas-apps/commit/21ac8e880940e4c3750a00aa7a62d214da6319e1))
* **truenas:** remove prep helper yq dependency ([#754](https://github.com/DevSecNinja/truenas-apps/issues/754)) ([72f961e](https://github.com/DevSecNinja/truenas-apps/commit/72f961eecb15a2a9670e03f0ebab02d3b77253ea))
* **tubesync:** allow root startup to access app-owned directories ([#755](https://github.com/DevSecNinja/truenas-apps/issues/755)) ([d234556](https://github.com/DevSecNinja/truenas-apps/commit/d234556d9eeb564a80565f1d94e92b175a0ac14f))

## [1.1.0](https://github.com/DevSecNinja/truenas-apps/compare/v1.0.0...v1.1.0) (2026-09-07)


### Features

* **ci:** add Renovate PR cooldown caller workflow ([#581](https://github.com/DevSecNinja/truenas-apps/issues/581)) ([b78fe06](https://github.com/DevSecNinja/truenas-apps/commit/b78fe06bb68e0d857f2b081476673e73a4372926))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.6.1 ➔ 2026.7.1 ) [automerge] ([#547](https://github.com/DevSecNinja/truenas-apps/issues/547)) ([1fd8a61](https://github.com/DevSecNinja/truenas-apps/commit/1fd8a61ce873a2653487618659d513d660d4c897))
* **container:** update image docker.io/jgraph/drawio ( 30.0.4 ➔ 30.2.4 ) [automerge] ([#498](https://github.com/DevSecNinja/truenas-apps/issues/498)) ([e74acb2](https://github.com/DevSecNinja/truenas-apps/commit/e74acb2d99590f64f824cebd755f91da9f9b0ae1))
* **container:** update image docker.io/jgraph/drawio ( 30.2.7 ➔ 30.3.6 ) [automerge] ([#574](https://github.com/DevSecNinja/truenas-apps/issues/574)) ([ecaaf3c](https://github.com/DevSecNinja/truenas-apps/commit/ecaaf3ccf1c2d26ef978470a978cf1ffdfa4496d))
* **container:** update image docker.io/jgraph/drawio ( 30.3.13 ➔ 30.4.3 ) [automerge] ([#621](https://github.com/DevSecNinja/truenas-apps/issues/621)) ([a916cf2](https://github.com/DevSecNinja/truenas-apps/commit/a916cf2484f5c31703bef3d5d2c44e240281dc2d))
* **container:** Update image docker.io/jgraph/drawio ( 30.4.3 ➔ 31.0.2 ) ([#626](https://github.com/DevSecNinja/truenas-apps/issues/626)) ([71d0483](https://github.com/DevSecNinja/truenas-apps/commit/71d0483a08424ac8f53e96c6d2e8471e6c490a0a))
* **container:** update image docker.io/jgraph/drawio ( 31.0.2 ➔ 31.1.2 ) [automerge] ([#654](https://github.com/DevSecNinja/truenas-apps/issues/654)) ([85ecbf7](https://github.com/DevSecNinja/truenas-apps/commit/85ecbf7e104cc556915d0c5513ddacda2fde5516))
* **container:** update image docker.io/library/alpine ( 3.23 ➔ 3.24 ) [automerge] ([#500](https://github.com/DevSecNinja/truenas-apps/issues/500)) ([37e37b3](https://github.com/DevSecNinja/truenas-apps/commit/37e37b31f4c1160a70c06f70c6474d17c651bb9c))
* **container:** update image docker.io/linuxserver/qbittorrent ( 5.1.4 ➔ 5.2.2 ) [automerge] ([#655](https://github.com/DevSecNinja/truenas-apps/issues/655)) ([670f7fd](https://github.com/DevSecNinja/truenas-apps/commit/670f7fdefb4197781eaadedf2b6759d9d5828698))
* **container:** Update image docker.io/mendhak/http-https-echo ( 40 ➔ 41 ) ([#488](https://github.com/DevSecNinja/truenas-apps/issues/488)) ([1f9773a](https://github.com/DevSecNinja/truenas-apps/commit/1f9773a504feeccf4bb1de511253c37e7866f6b8))
* **container:** update image docker.io/outlinewiki/outline ( 1.8.1 ➔ 1.9.0 ) [automerge] ([#548](https://github.com/DevSecNinja/truenas-apps/issues/548)) ([c82c2c4](https://github.com/DevSecNinja/truenas-apps/commit/c82c2c497b40cfc98415be634bf4c3f29ad792a2))
* **container:** update image ghcr.io/alexta69/metube ( 2026.04.09 ➔ 2026.07.24 ) [automerge] ([#575](https://github.com/DevSecNinja/truenas-apps/issues/575)) ([0c76916](https://github.com/DevSecNinja/truenas-apps/commit/0c76916b25acc67071a3e8f83fdebb5f8a674a2a))
* **container:** update image ghcr.io/alexta69/metube ( 2026.07.24 ➔ 2026.08.04 ) [automerge] ([#656](https://github.com/DevSecNinja/truenas-apps/issues/656)) ([d2f7a15](https://github.com/DevSecNinja/truenas-apps/commit/d2f7a159f0e6bf622c2e4a900aed949bc59a3e90))
* **container:** update image ghcr.io/bitwarden/lite ( 2026.4.0 ➔ 2026.7.0 ) [automerge] ([#576](https://github.com/DevSecNinja/truenas-apps/issues/576)) ([1f830c2](https://github.com/DevSecNinja/truenas-apps/commit/1f830c219b4c7c1cbbdd0e9001cd4023ffac5380))
* **container:** update image ghcr.io/coleifer/sqlite-web ( 0.7.2 ➔ 0.8.0 ) [automerge] ([#657](https://github.com/DevSecNinja/truenas-apps/issues/657)) ([c8c8cd4](https://github.com/DevSecNinja/truenas-apps/commit/c8c8cd45269747190a9f7ac3a92b9054fc888fdf))
* **container:** update image ghcr.io/esphome/esphome ( 2026.4.0 ➔ 2026.7.2 ) [automerge] ([#577](https://github.com/DevSecNinja/truenas-apps/issues/577)) ([dab7735](https://github.com/DevSecNinja/truenas-apps/commit/dab773544bb6acac3d54c97bfed14b279e598c58))
* **container:** update image ghcr.io/gethomepage/homepage ( v1.12.3 ➔ v1.13.2 ) [automerge] ([#578](https://github.com/DevSecNinja/truenas-apps/issues/578)) ([47bb71b](https://github.com/DevSecNinja/truenas-apps/commit/47bb71b2cb5197507a785f2da9bb0e8524be9da9))
* **container:** update image ghcr.io/italypaleale/traefik-forward-auth ( 4.13.0 ➔ 4.14.1 ) [automerge] ([#658](https://github.com/DevSecNinja/truenas-apps/issues/658)) ([ad6780b](https://github.com/DevSecNinja/truenas-apps/commit/ad6780bc5ad335ca61d777301a54be6477c959dc))
* **container:** update image ghcr.io/italypaleale/traefik-forward-auth ( 4.8.0 ➔ 4.13.0 ) [automerge] ([#579](https://github.com/DevSecNinja/truenas-apps/issues/579)) ([7df4b36](https://github.com/DevSecNinja/truenas-apps/commit/7df4b363a698954e0b06915d976f9ce3e3b387e8))
* **container:** update image ghcr.io/meeb/tubesync ( v0.17.1 ➔ v0.18.2 ) [automerge] ([#580](https://github.com/DevSecNinja/truenas-apps/issues/580)) ([f5d884b](https://github.com/DevSecNinja/truenas-apps/commit/f5d884b43cb467a97ba3065a9e9f025cdf210b64))
* **container:** update image ghcr.io/openclaw/openclaw ( 2026.4.29 ➔ 2026.7.1 ) [automerge] ([#582](https://github.com/DevSecNinja/truenas-apps/issues/582)) ([3738301](https://github.com/DevSecNinja/truenas-apps/commit/3738301ba5f0b2dedb3ebf146d2b2a53df145b58))
* **container:** update image ghcr.io/spottarr/spottarr ( 1.16.0 ➔ 1.18.1 ) [automerge] ([#583](https://github.com/DevSecNinja/truenas-apps/issues/583)) ([e2dd414](https://github.com/DevSecNinja/truenas-apps/commit/e2dd414c67e7b6c823671c378d5540abf1465ece))
* **container:** update image ghcr.io/spottarr/spottarr ( 1.18.1 ➔ 1.20.0 ) [automerge] ([#659](https://github.com/DevSecNinja/truenas-apps/issues/659)) ([2ad01c1](https://github.com/DevSecNinja/truenas-apps/commit/2ad01c10678f771ebc12b8b50f843528496b6b5b))
* **container:** update image lscr.io/linuxserver/prowlarr ( version-2.3.5.5327 ➔ version-2.5.2.5491 ) [automerge] ([#584](https://github.com/DevSecNinja/truenas-apps/issues/584)) ([f829d2e](https://github.com/DevSecNinja/truenas-apps/commit/f829d2e46ca0e38d47627c53971cfbee9f549c1e))
* **container:** update image lscr.io/linuxserver/radarr ( version-6.0.4.10291 ➔ version-6.3.0.10514 ) [automerge] ([#585](https://github.com/DevSecNinja/truenas-apps/issues/585)) ([8d431c6](https://github.com/DevSecNinja/truenas-apps/commit/8d431c657d5b7a6f862d909a14eb3f8ba24f1af6))
* **container:** update image lscr.io/linuxserver/socket-proxy ( version-3.2.14-r0 ➔ version-3.4.2-r0 ) [automerge] ([#586](https://github.com/DevSecNinja/truenas-apps/issues/586)) ([e653e8c](https://github.com/DevSecNinja/truenas-apps/commit/e653e8cfa9e7152daaaddd6d113d8b177b12e93c))
* **container:** update image lscr.io/linuxserver/unifi-network-application ( version-10.3.55 ➔ version-10.4.57 ) [automerge] ([#587](https://github.com/DevSecNinja/truenas-apps/issues/587)) ([f6d4203](https://github.com/DevSecNinja/truenas-apps/commit/f6d4203d61a9c870d488842b2b080ea1149ff2b2))
* **container:** update image quay.io/prometheuscommunity/postgres-exporter ( v0.19.1 ➔ v0.20.1 ) [automerge] ([#588](https://github.com/DevSecNinja/truenas-apps/issues/588)) ([4fc3225](https://github.com/DevSecNinja/truenas-apps/commit/4fc322569a23266c58d2499c4f95cc896a3d25da))
* **container:** update immich monorepo ( v2.6.3 ➔ v2.7.5 ) [automerge] ([#589](https://github.com/DevSecNinja/truenas-apps/issues/589)) ([edf9ed0](https://github.com/DevSecNinja/truenas-apps/commit/edf9ed06ffdbb5eee5aa6197a41e85e9a5745563))
* **container:** Update immich monorepo ( v2.7.5 ➔ v3.0.3 ) ([#590](https://github.com/DevSecNinja/truenas-apps/issues/590)) ([a710413](https://github.com/DevSecNinja/truenas-apps/commit/a710413d6158e3901c6b3bf672af61b4180ae990))
* **container:** update immich monorepo ( v3.0.3 ➔ v3.1.0 ) [automerge] ([#603](https://github.com/DevSecNinja/truenas-apps/issues/603)) ([5dd54f7](https://github.com/DevSecNinja/truenas-apps/commit/5dd54f7de5aeb6bcf1c3bcd1b4eb7a91094729d6))
* **dawarich:** add secure location tracking stack ([#728](https://github.com/DevSecNinja/truenas-apps/issues/728)) ([feb54ec](https://github.com/DevSecNinja/truenas-apps/commit/feb54ec1ba71bdb0870a0d8e6913defa4318e95b))
* **dawarich:** add secure location tracking stack ([#736](https://github.com/DevSecNinja/truenas-apps/issues/736)) ([c70db1b](https://github.com/DevSecNinja/truenas-apps/commit/c70db1bb38c99f7b2d99e0f791d24332ddbb239c))
* **github-release:** update release devsecninja/dotfiles ( v0.4.0 ➔ v0.5.0 ) [automerge] ([#484](https://github.com/DevSecNinja/truenas-apps/issues/484)) ([943321a](https://github.com/DevSecNinja/truenas-apps/commit/943321aae1461c9720cc70ac38a0784479cc5efc))
* **github-release:** update release devsecninja/dotfiles ( v0.5.0 ➔ v0.6.0 ) [automerge] ([#526](https://github.com/DevSecNinja/truenas-apps/issues/526)) ([cec487a](https://github.com/DevSecNinja/truenas-apps/commit/cec487ae461a23645b977b075328fcc732f95d68))
* **github-release:** update release jdx/mise ( v2026.6.14 ➔ v2026.7.0 ) [automerge] ([#527](https://github.com/DevSecNinja/truenas-apps/issues/527)) ([f9c25e1](https://github.com/DevSecNinja/truenas-apps/commit/f9c25e17fc66f4cc60be063bfa080031bf236f35))
* **github-release:** update release jdx/mise ( v2026.7.18 ➔ v2026.8.0 ) [automerge] ([#663](https://github.com/DevSecNinja/truenas-apps/issues/663)) ([9f54f26](https://github.com/DevSecNinja/truenas-apps/commit/9f54f2663bb4209e669fb67a5e747c10a7d0d6cf))
* **linuxserver:** pull linuxserver images from docker.io ([#641](https://github.com/DevSecNinja/truenas-apps/issues/641)) ([c94f96a](https://github.com/DevSecNinja/truenas-apps/commit/c94f96aea06d945afde317c749908c96fcaffca5))
* **mise:** update tool bats ( 1.13.0 ➔ 1.14.0 ) [automerge] ([#624](https://github.com/DevSecNinja/truenas-apps/issues/624)) ([fe05969](https://github.com/DevSecNinja/truenas-apps/commit/fe059691854ba04380af7e29fb76fd35300e142b))
* **mise:** update tool docker-compose ( 5.1.4 ➔ 5.2.0 ) [automerge] ([#512](https://github.com/DevSecNinja/truenas-apps/issues/512)) ([9353952](https://github.com/DevSecNinja/truenas-apps/commit/9353952510119a8557fc3b6ae9a81803990c177a))
* **mise:** update tool docker-compose ( 5.2.0 ➔ 5.3.0 ) [automerge] ([#528](https://github.com/DevSecNinja/truenas-apps/issues/528)) ([62f6717](https://github.com/DevSecNinja/truenas-apps/commit/62f6717b906d32d73347160a4e1bf522ec64bc49))
* **mise:** update tool dprint ( 0.54.0 ➔ 0.55.0 ) [automerge] ([#516](https://github.com/DevSecNinja/truenas-apps/issues/516)) ([c1bf5f4](https://github.com/DevSecNinja/truenas-apps/commit/c1bf5f411a6aa6615f47df5b4858aca385ad3111))
* **mise:** update tool pipx ( 1.14.1 ➔ 1.15.0 ) [automerge] ([#513](https://github.com/DevSecNinja/truenas-apps/issues/513)) ([6614516](https://github.com/DevSecNinja/truenas-apps/commit/6614516f71d85b569cbe2d0e8e4967f5f41df60e))
* **mise:** update tool pipx ( 1.15.0 ➔ 1.16.0 ) [automerge] ([#604](https://github.com/DevSecNinja/truenas-apps/issues/604)) ([c8d1865](https://github.com/DevSecNinja/truenas-apps/commit/c8d18650b71e35d187d0b0d1d42983a06d7cc89e))
* **mise:** update tool task ( 3.51.1 ➔ 3.52.0 ) [automerge] ([#529](https://github.com/DevSecNinja/truenas-apps/issues/529)) ([1c501be](https://github.com/DevSecNinja/truenas-apps/commit/1c501be3e1628d6c850e25be93401fa3072cf312))
* **mise:** update tool trivy ( 0.71.2 ➔ 0.72.0 ) [automerge] ([#530](https://github.com/DevSecNinja/truenas-apps/issues/530)) ([b992c6b](https://github.com/DevSecNinja/truenas-apps/commit/b992c6b059ceb0054cf706310d932e87df928873))
* **mise:** update tool zizmor ( 1.25.2 ➔ 1.26.1 ) [automerge] ([#502](https://github.com/DevSecNinja/truenas-apps/issues/502)) ([2cedd16](https://github.com/DevSecNinja/truenas-apps/commit/2cedd16d828c22579649b514c0c7e90e1a47f40e))
* **mise:** update tool zizmor ( 1.26.1 ➔ 1.27.0 ) [automerge] ([#605](https://github.com/DevSecNinja/truenas-apps/issues/605)) ([a6a3ee9](https://github.com/DevSecNinja/truenas-apps/commit/a6a3ee95b1d6dbfbaa40c332644eb95e8ef0a996))
* **mise:** update tool zizmor ( 1.27.0 ➔ 1.28.0 ) [automerge] ([#625](https://github.com/DevSecNinja/truenas-apps/issues/625)) ([f615afd](https://github.com/DevSecNinja/truenas-apps/commit/f615afda5717ea55c2ae5afb8c43309e63608625))
* **mise:** update tool zizmor ( 1.28.0 ➔ 1.29.0 ) [automerge] ([#664](https://github.com/DevSecNinja/truenas-apps/issues/664)) ([8903f14](https://github.com/DevSecNinja/truenas-apps/commit/8903f149777ca79c3f327286f68d4638a271208c))
* **sops:** add generate-once secret bootstrap ([#730](https://github.com/DevSecNinja/truenas-apps/issues/730)) ([66ea500](https://github.com/DevSecNinja/truenas-apps/commit/66ea500afb2d74e8d19fffd17b20ff1311568006))
* **tubesync:** update README and compose file to reflect s6-overlay init system changes ([45191da](https://github.com/DevSecNinja/truenas-apps/commit/45191da749a7738e4b385d30263be171cf9916d1))


### Bug Fixes

* **adguard:** restore Unbound config includes ([#689](https://github.com/DevSecNinja/truenas-apps/issues/689)) ([1616fa1](https://github.com/DevSecNinja/truenas-apps/commit/1616fa158023732d0631484e69368ca1de7172c3))
* **ci:** lower stale image threshold to 90 days ([#550](https://github.com/DevSecNinja/truenas-apps/issues/550)) ([b5a4d8f](https://github.com/DevSecNinja/truenas-apps/commit/b5a4d8f77a1bc4bbd068922f716658d22fe73597))
* **container:** update image docker.io/adguard/adguardhome ( v0.107.77 ➔ v0.107.78 ) [automerge] ([#593](https://github.com/DevSecNinja/truenas-apps/issues/593)) ([1079ed8](https://github.com/DevSecNinja/truenas-apps/commit/1079ed8568d73d4b840042d824207791112e3632))
* **container:** update image docker.io/amir20/dozzle ( v10.6.10 ➔ v10.6.11 ) [automerge] ([#608](https://github.com/DevSecNinja/truenas-apps/issues/608)) ([73b316f](https://github.com/DevSecNinja/truenas-apps/commit/73b316f956df162043d402fa7410ba1dd0a84fb8))
* **container:** update image docker.io/amir20/dozzle ( v10.6.11 ➔ v10.6.12 ) [automerge] ([#644](https://github.com/DevSecNinja/truenas-apps/issues/644)) ([bdfb5bc](https://github.com/DevSecNinja/truenas-apps/commit/bdfb5bccbe76b0bca8a0256fd93ffd1c9f146d32))
* **container:** update image docker.io/amir20/dozzle ( v10.6.12 ➔ v10.6.14 ) [automerge] ([#649](https://github.com/DevSecNinja/truenas-apps/issues/649)) ([74f8ab9](https://github.com/DevSecNinja/truenas-apps/commit/74f8ab948881a029a512253086e11399ce07c01a))
* **container:** update image docker.io/amir20/dozzle ( v10.6.5 ➔ v10.6.6 ) [automerge] ([#492](https://github.com/DevSecNinja/truenas-apps/issues/492)) ([e2eca93](https://github.com/DevSecNinja/truenas-apps/commit/e2eca932e58697fe78322a00b0ea258a78cab137))
* **container:** update image docker.io/amir20/dozzle ( v10.6.6 ➔ v10.6.7 ) [automerge] ([#520](https://github.com/DevSecNinja/truenas-apps/issues/520)) ([6b4e8a0](https://github.com/DevSecNinja/truenas-apps/commit/6b4e8a01a9239f4743222599ea116c539f057f66))
* **container:** update image docker.io/amir20/dozzle ( v10.6.7 ➔ v10.6.8 ) [automerge] ([#537](https://github.com/DevSecNinja/truenas-apps/issues/537)) ([f86cdab](https://github.com/DevSecNinja/truenas-apps/commit/f86cdabafb3f2480931877396f41068205c7773b))
* **container:** update image docker.io/amir20/dozzle ( v10.6.8 ➔ v10.6.9 ) [automerge] ([#542](https://github.com/DevSecNinja/truenas-apps/issues/542)) ([35ac700](https://github.com/DevSecNinja/truenas-apps/commit/35ac70086715c7441e06f5d06b7e846f1881d330))
* **container:** update image docker.io/amir20/dozzle ( v10.6.9 ➔ v10.6.10 ) [automerge] ([#594](https://github.com/DevSecNinja/truenas-apps/issues/594)) ([9f97203](https://github.com/DevSecNinja/truenas-apps/commit/9f972035aa7813180a715672c94723205dda1bff))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.6.0 ➔ 2026.6.1 ) [automerge] ([#493](https://github.com/DevSecNinja/truenas-apps/issues/493)) ([3d9317a](https://github.com/DevSecNinja/truenas-apps/commit/3d9317a3075347266e5dbeb8ae9ef8cfe5a6dffa))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.7.1 ➔ 2026.7.2 ) [automerge] ([#595](https://github.com/DevSecNinja/truenas-apps/issues/595)) ([d55891f](https://github.com/DevSecNinja/truenas-apps/commit/d55891f7b473e8e206d9038ab4db85f1588bb1c5))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.7.2 ➔ 2026.7.3 ) [automerge] ([#611](https://github.com/DevSecNinja/truenas-apps/issues/611)) ([e6c616f](https://github.com/DevSecNinja/truenas-apps/commit/e6c616fd5cd69131ca40ed7cca677bc2b75615d2))
* **container:** update image docker.io/jgraph/drawio ( 30.0.2 ➔ 30.0.4 ) [automerge] ([#494](https://github.com/DevSecNinja/truenas-apps/issues/494)) ([14297ad](https://github.com/DevSecNinja/truenas-apps/commit/14297adbce1d45cb3b8428e5936e27d76fad732d))
* **container:** update image docker.io/jgraph/drawio ( 30.2.4 ➔ 30.2.5 ) [automerge] ([#507](https://github.com/DevSecNinja/truenas-apps/issues/507)) ([e0bacbc](https://github.com/DevSecNinja/truenas-apps/commit/e0bacbcf5eb8c2059735fc9e197430df2f561344))
* **container:** update image docker.io/jgraph/drawio ( 30.2.5 ➔ 30.2.6 ) [automerge] ([#521](https://github.com/DevSecNinja/truenas-apps/issues/521)) ([c7225a6](https://github.com/DevSecNinja/truenas-apps/commit/c7225a6899637f854931df852a091fba363b5568))
* **container:** update image docker.io/jgraph/drawio ( 30.2.6 ➔ 30.2.7 ) [automerge] ([#538](https://github.com/DevSecNinja/truenas-apps/issues/538)) ([a875ebb](https://github.com/DevSecNinja/truenas-apps/commit/a875ebb386b3f9e57d2914ff0308029ca4c1215e))
* **container:** update image docker.io/jgraph/drawio ( 30.3.6 ➔ 30.3.13 ) [automerge] ([#596](https://github.com/DevSecNinja/truenas-apps/issues/596)) ([326bc4f](https://github.com/DevSecNinja/truenas-apps/commit/326bc4f9e0d1d555d0c524513caf30094788ff8f))
* **container:** update image docker.io/library/mongo ( 8.3.3 ➔ 8.3.4 ) [automerge] ([#479](https://github.com/DevSecNinja/truenas-apps/issues/479)) ([f154506](https://github.com/DevSecNinja/truenas-apps/commit/f154506302de5be11c1338898ee3c049858e4c3d))
* **container:** update image docker.io/linuxserver/bazarr ( version-v1.5.3 ➔ version-v1.5.6 ) [automerge] ([#645](https://github.com/DevSecNinja/truenas-apps/issues/645)) ([e54c4f9](https://github.com/DevSecNinja/truenas-apps/commit/e54c4f9d9a1da53d600b4c710ed82d9b1e1c4dae))
* **container:** update image docker.io/outlinewiki/outline ( 1.9.0 ➔ 1.9.1 ) [automerge] ([#570](https://github.com/DevSecNinja/truenas-apps/issues/570)) ([c094c57](https://github.com/DevSecNinja/truenas-apps/commit/c094c57ec11b292604c84c4b7583fae41d6ffdde))
* **container:** update image docker.io/outlinewiki/outline ( 1.9.1 ➔ 1.9.2 ) [automerge] ([#612](https://github.com/DevSecNinja/truenas-apps/issues/612)) ([5a4879a](https://github.com/DevSecNinja/truenas-apps/commit/5a4879a0b226419e3d38121028c10187f8284d5a))
* **container:** update image ghcr.io/alexta69/metube ( 2026.08.04 ➔ 2026.08.15 ) [automerge] ([#662](https://github.com/DevSecNinja/truenas-apps/issues/662)) ([47e08b4](https://github.com/DevSecNinja/truenas-apps/commit/47e08b472ca31c8c5ef65607428d5b4507f6d5bf))
* **container:** update image ghcr.io/alexta69/metube ( 2026.08.15 ➔ 2026.08.16 ) [automerge] ([#665](https://github.com/DevSecNinja/truenas-apps/issues/665)) ([92d135a](https://github.com/DevSecNinja/truenas-apps/commit/92d135abf17101e3e81820685ea6142eb55f3d61))
* **container:** update image ghcr.io/bitwarden/lite ( 2026.7.0 ➔ 2026.7.2 ) [automerge] ([#640](https://github.com/DevSecNinja/truenas-apps/issues/640)) ([bd3c4a7](https://github.com/DevSecNinja/truenas-apps/commit/bd3c4a753dc36687e5d86dcdd6a8afc17e194fbb))
* **container:** update image ghcr.io/blakeblackshear/frigate ( 0.17.1 ➔ 0.17.2 ) [automerge] ([#571](https://github.com/DevSecNinja/truenas-apps/issues/571)) ([2e9be5c](https://github.com/DevSecNinja/truenas-apps/commit/2e9be5c4bff6edad6280e75cdb619002d6488531))
* **container:** update image ghcr.io/esphome/esphome ( 2026.7.2 ➔ 2026.7.4 ) [automerge] ([#646](https://github.com/DevSecNinja/truenas-apps/issues/646)) ([cb928dd](https://github.com/DevSecNinja/truenas-apps/commit/cb928dd9038d7691901c90880287d359c4ad4498))
* **container:** update image ghcr.io/meeb/tubesync ( v0.18.2 ➔ v0.18.3 ) [automerge] ([#651](https://github.com/DevSecNinja/truenas-apps/issues/651)) ([2e526e4](https://github.com/DevSecNinja/truenas-apps/commit/2e526e4c6fa6e239a51e87a3a11069db13a41a02))
* **container:** update image lscr.io/linuxserver/plex ( version-1.43.0.10492-121068a07 ➔ version-1.43.3.10828-00f62d37d ) [automerge] ([#572](https://github.com/DevSecNinja/truenas-apps/issues/572)) ([faa0c06](https://github.com/DevSecNinja/truenas-apps/commit/faa0c06889d6f9b479363a1c5656056bae0f6ac2))
* **container:** update image lscr.io/linuxserver/sonarr ( version-4.0.17.2952 ➔ version-4.0.19.2979 ) [automerge] ([#573](https://github.com/DevSecNinja/truenas-apps/issues/573)) ([a697220](https://github.com/DevSecNinja/truenas-apps/commit/a697220def9c3dc09279cf1ed60d9206a449d243))
* **dccd:** downgrade missing TrueNAS app config dir log from WARN to INFO ([#534](https://github.com/DevSecNinja/truenas-apps/issues/534)) ([58a5105](https://github.com/DevSecNinja/truenas-apps/commit/58a5105d42beaf62f4f89d8b0c96da3f906fb112))
* **dccd:** reclassify routine log levels to route to stdout instead of stderr ([#532](https://github.com/DevSecNinja/truenas-apps/issues/532)) ([a2e494d](https://github.com/DevSecNinja/truenas-apps/commit/a2e494dd105b13658a657686c6549f5aab91b9d3))
* **dhi:** bump pruned dhi.io tags to restore Renovate updates ([#637](https://github.com/DevSecNinja/truenas-apps/issues/637)) ([d8396df](https://github.com/DevSecNinja/truenas-apps/commit/d8396df40ac01ceac4e0760658d9c555e19bc273))
* **github-release:** update release getsops/sops ( v3.13.1 ➔ v3.13.2 ) [automerge] ([#522](https://github.com/DevSecNinja/truenas-apps/issues/522)) ([9255f4e](https://github.com/DevSecNinja/truenas-apps/commit/9255f4ef809f3232021c4c4c3efe6cbd34a17bbc))
* **github-release:** update release getsops/sops ( v3.13.2 ➔ v3.13.3 ) [automerge] ([#615](https://github.com/DevSecNinja/truenas-apps/issues/615)) ([8034966](https://github.com/DevSecNinja/truenas-apps/commit/8034966e131a050ffc5323b664db08511de47f11))
* **github-release:** update release jdx/mise ( v2026.6.11 ➔ v2026.6.14 ) [automerge] ([#508](https://github.com/DevSecNinja/truenas-apps/issues/508)) ([affb105](https://github.com/DevSecNinja/truenas-apps/commit/affb105e3100cf106bbc677acf371de4a2e1ea9e))
* **github-release:** update release jdx/mise ( v2026.6.3 ➔ v2026.6.4 ) [automerge] ([#477](https://github.com/DevSecNinja/truenas-apps/issues/477)) ([21c99be](https://github.com/DevSecNinja/truenas-apps/commit/21c99bec4fdc445eb4f433cdd11233a3b999f5ac))
* **github-release:** update release jdx/mise ( v2026.6.4 ➔ v2026.6.5 ) [automerge] ([#481](https://github.com/DevSecNinja/truenas-apps/issues/481)) ([afeb57a](https://github.com/DevSecNinja/truenas-apps/commit/afeb57a3117c8dfecabf90690ad9d4d0e7d05e5b))
* **github-release:** update release jdx/mise ( v2026.6.5 ➔ v2026.6.6 ) [automerge] ([#483](https://github.com/DevSecNinja/truenas-apps/issues/483)) ([2e7eff1](https://github.com/DevSecNinja/truenas-apps/commit/2e7eff118734128d2459ec0f2fa11aa8c9e50e9b))
* **github-release:** update release jdx/mise ( v2026.6.6 ➔ v2026.6.7 ) [automerge] ([#487](https://github.com/DevSecNinja/truenas-apps/issues/487)) ([0d997a4](https://github.com/DevSecNinja/truenas-apps/commit/0d997a48be2c6616f926beac3962b21dd539e080))
* **github-release:** update release jdx/mise ( v2026.6.9 ➔ v2026.6.11 ) [automerge] ([#495](https://github.com/DevSecNinja/truenas-apps/issues/495)) ([3991fe3](https://github.com/DevSecNinja/truenas-apps/commit/3991fe36532b0e0ab4d9eb68b060b0f4278b87f9))
* **github-release:** update release jdx/mise ( v2026.7.0 ➔ v2026.7.5 ) [automerge] ([#540](https://github.com/DevSecNinja/truenas-apps/issues/540)) ([bc40b3d](https://github.com/DevSecNinja/truenas-apps/commit/bc40b3d5173476fc9fc27d07215b7fd6673a047b))
* **github-release:** update release jdx/mise ( v2026.7.12 ➔ v2026.7.13 ) [automerge] ([#619](https://github.com/DevSecNinja/truenas-apps/issues/619)) ([636995f](https://github.com/DevSecNinja/truenas-apps/commit/636995f52ec073816ee750a8caaf29569848ccd9))
* **github-release:** update release jdx/mise ( v2026.7.13 ➔ v2026.7.18 ) [automerge] ([#652](https://github.com/DevSecNinja/truenas-apps/issues/652)) ([140731a](https://github.com/DevSecNinja/truenas-apps/commit/140731a35de416b8024a097f0f3672d97a271f8f))
* **github-release:** update release jdx/mise ( v2026.7.5 ➔ v2026.7.7 ) [automerge] ([#600](https://github.com/DevSecNinja/truenas-apps/issues/600)) ([eead11d](https://github.com/DevSecNinja/truenas-apps/commit/eead11d8a08b6a7359fa7258174c55810064efd2))
* **github-release:** update release jdx/mise ( v2026.7.7 ➔ v2026.7.12 ) [automerge] ([#616](https://github.com/DevSecNinja/truenas-apps/issues/616)) ([59f0443](https://github.com/DevSecNinja/truenas-apps/commit/59f0443461004b1851aaa480f80b812f1935fe21))
* images with latest tag should still be updated by Renovate ([#628](https://github.com/DevSecNinja/truenas-apps/issues/628)) ([5b0d481](https://github.com/DevSecNinja/truenas-apps/commit/5b0d48156af905b3255cf985afc9f2ad89696507))
* **mise:** update tool docker-compose ( 5.3.0 ➔ 5.3.1 ) [automerge] ([#543](https://github.com/DevSecNinja/truenas-apps/issues/543)) ([0a62e9e](https://github.com/DevSecNinja/truenas-apps/commit/0a62e9e69c67547dc151b3f88eb1521483fbe0fc))
* **mise:** update tool dprint ( 0.55.0 ➔ 0.55.1 ) [automerge] ([#517](https://github.com/DevSecNinja/truenas-apps/issues/517)) ([1d8356d](https://github.com/DevSecNinja/truenas-apps/commit/1d8356d145a497ced5333dec48494392bcf43e8b))
* **mise:** update tool dprint ( 0.55.1 ➔ 0.55.2 ) [automerge] ([#601](https://github.com/DevSecNinja/truenas-apps/issues/601)) ([e245fd6](https://github.com/DevSecNinja/truenas-apps/commit/e245fd6f0c05dd7464237e65506a1ff149202054))
* **mise:** update tool lefthook ( 2.1.9 ➔ 2.1.10 ) [automerge] ([#544](https://github.com/DevSecNinja/truenas-apps/issues/544)) ([03a9595](https://github.com/DevSecNinja/truenas-apps/commit/03a9595a1e79a038463503781847af111948ea7e))
* **mise:** update tool pipx ( 1.14.0 ➔ 1.14.1 ) [automerge] ([#496](https://github.com/DevSecNinja/truenas-apps/issues/496)) ([3fe9e14](https://github.com/DevSecNinja/truenas-apps/commit/3fe9e14f0b1724f811405b35023ef72a3a3a9eda))
* **mise:** update tool pipx ( 1.16.0 ➔ 1.16.2 ) [automerge] ([#618](https://github.com/DevSecNinja/truenas-apps/issues/618)) ([3301f52](https://github.com/DevSecNinja/truenas-apps/commit/3301f52f08fc2a86067e72ad17f99af83a12bc46))
* **mise:** update tool pipx ( 1.16.2 ➔ 1.16.5 ) [automerge] ([#653](https://github.com/DevSecNinja/truenas-apps/issues/653)) ([9dbbabc](https://github.com/DevSecNinja/truenas-apps/commit/9dbbabcaffd5d271c5e348dc2a99eacd1f056b47))
* **mise:** update tool pipx:check-jsonschema ( 0.37.2 ➔ 0.37.3 ) [automerge] ([#480](https://github.com/DevSecNinja/truenas-apps/issues/480)) ([20bc469](https://github.com/DevSecNinja/truenas-apps/commit/20bc469dcf0f318bcfd36aa8f98be20458f01721))
* **mise:** update tool pipx:check-jsonschema ( 0.37.3 ➔ 0.37.4 ) [automerge] ([#523](https://github.com/DevSecNinja/truenas-apps/issues/523)) ([4513bd3](https://github.com/DevSecNinja/truenas-apps/commit/4513bd3ca033e26715ec3816218cf1f783f5e6f7))
* **mise:** update tool pipx:checkov ( 3.3.1 ➔ 3.3.2 ) [automerge] ([#510](https://github.com/DevSecNinja/truenas-apps/issues/510)) ([8147fee](https://github.com/DevSecNinja/truenas-apps/commit/8147feee07d4a8cc3a7db24692c4d0a8df8a4408))
* **mise:** update tool pipx:checkov ( 3.3.2 ➔ 3.3.6 ) [automerge] ([#524](https://github.com/DevSecNinja/truenas-apps/issues/524)) ([8598f1b](https://github.com/DevSecNinja/truenas-apps/commit/8598f1b4938dda8604f732af950975b90530f4fc))
* **mise:** update tool pipx:checkov ( 3.3.6 ➔ 3.3.8 ) [automerge] ([#545](https://github.com/DevSecNinja/truenas-apps/issues/545)) ([c1e220e](https://github.com/DevSecNinja/truenas-apps/commit/c1e220e4abb5e0666e6a25c515476e3628c96db8))
* **mise:** update tool pipx:checkov ( 3.3.8 ➔ 3.3.9 ) [automerge] ([#666](https://github.com/DevSecNinja/truenas-apps/issues/666)) ([a25687a](https://github.com/DevSecNinja/truenas-apps/commit/a25687a78972afb00adcb4d9205e61ed8df9f4f4))
* **mise:** update tool pipx:mkdocs-material ( 9.7.6 ➔ 9.7.7 ) [automerge] ([#602](https://github.com/DevSecNinja/truenas-apps/issues/602)) ([b396c2a](https://github.com/DevSecNinja/truenas-apps/commit/b396c2a6abc12736a67ab927d97d480c0b33cb27))
* **mise:** update tool sops ( 3.13.1 ➔ 3.13.2 ) [automerge] ([#525](https://github.com/DevSecNinja/truenas-apps/issues/525)) ([1977858](https://github.com/DevSecNinja/truenas-apps/commit/19778584b1ec455027b1bcfac6298de1e15b57ff))
* **mise:** update tool sops ( 3.13.2 ➔ 3.13.3 ) [automerge] ([#620](https://github.com/DevSecNinja/truenas-apps/issues/620)) ([9462191](https://github.com/DevSecNinja/truenas-apps/commit/946219114758d7b8a1b7f95801d329c4f5c7e835))
* **mise:** update tool trivy ( 0.71.0 ➔ 0.71.1 ) [automerge] ([#497](https://github.com/DevSecNinja/truenas-apps/issues/497)) ([6c533c4](https://github.com/DevSecNinja/truenas-apps/commit/6c533c4bf04ee2b468c1bae949dee8d093431bf4))
* **mise:** update tool trivy ( 0.71.1 ➔ 0.71.2 ) [automerge] ([#499](https://github.com/DevSecNinja/truenas-apps/issues/499)) ([5e0401d](https://github.com/DevSecNinja/truenas-apps/commit/5e0401d2f9ca661e3e81707063556a0cc132192d))
* **renovate:** ignore qbittorrent versions from retired tag scheme ([#647](https://github.com/DevSecNinja/truenas-apps/issues/647)) ([e7124e8](https://github.com/DevSecNinja/truenas-apps/commit/e7124e8cf252eda22b383fedd21851d3957cb528))
* **renovate:** re-enable digest updates for main-pinned workflows ([#636](https://github.com/DevSecNinja/truenas-apps/issues/636)) ([95cc85b](https://github.com/DevSecNinja/truenas-apps/commit/95cc85b05462cb80d33e4a51bf71866e463a9765))
* **renovate:** unstall stale image updates ([#685](https://github.com/DevSecNinja/truenas-apps/issues/685)) ([3a0405b](https://github.com/DevSecNinja/truenas-apps/commit/3a0405b9ad9c1d1951785667544f6c9c66a9a31a))
* **sabnzbd:** move to lscr.io and a version-* tag ([#638](https://github.com/DevSecNinja/truenas-apps/issues/638)) ([63a21b3](https://github.com/DevSecNinja/truenas-apps/commit/63a21b35a32ffed7d299abfcb97a6f3434f6de2a))

## [1.0.0](https://github.com/DevSecNinja/truenas-apps/compare/v0.21.0...v1.0.0) (2026-06-26)


### ⚠ BREAKING CHANGES

* hadiscover service is removed. Destroy the vm-pool/apps/services/hadiscover dataset and remove the svc-app-hadiscover user/group (UID/GID 3121) on svlazext. Remove the api.hadiscover.com routing rule from the Cloudflare Zero Trust dashboard.

### Features

* add host-init.sh script for boot-time setup and document known issues with mDNS port conflict ([26e200a](https://github.com/DevSecNinja/truenas-apps/commit/26e200ad6d67175ff184f8af9d8d302f48674e77))
* add PERFORMANCE.md for recording server performance snapshots and update mkdocs.yml to include it in navigation ([3671c30](https://github.com/DevSecNinja/truenas-apps/commit/3671c30bcd69addb6b8856aa83ed02a35917adfd))
* **adguard-unbound:** add dotfiles zone ([#379](https://github.com/DevSecNinja/truenas-apps/issues/379)) ([1350ba6](https://github.com/DevSecNinja/truenas-apps/commit/1350ba60d5534edd7cf42fd02fc51aabec9aff84))
* **adguard-unbound:** add news domain name ([#380](https://github.com/DevSecNinja/truenas-apps/issues/380)) ([116cabb](https://github.com/DevSecNinja/truenas-apps/commit/116cabb57a95affd9f7c92e232ea82f9028e24de))
* **adguard:** add local zone for gh-compliance ([74b331c](https://github.com/DevSecNinja/truenas-apps/commit/74b331cb1b1362d95880918e6e801e773455eab1))
* **adguard:** Add local-zone for consolidate subdomain ([bb66dd2](https://github.com/DevSecNinja/truenas-apps/commit/bb66dd244db83941c6d90ea973fd790b2aca004b))
* **adguard:** add transparent local-zone for cleaning subdomain ([c40a1bf](https://github.com/DevSecNinja/truenas-apps/commit/c40a1bf9d6685295a9009a404e7e57f9a8ebc985))
* **adguard:** update A records and add new IP_SVLAZDEV variable ([cd7da26](https://github.com/DevSecNinja/truenas-apps/commit/cd7da26fa99a6c9515ead4a537103a66b5beed98))
* **bitwarden:** add tiredofit db-backup sidecar ([#328](https://github.com/DevSecNinja/truenas-apps/issues/328)) ([6043396](https://github.com/DevSecNinja/truenas-apps/commit/60433962ae6f04eb35474a7088198b144dcaa6a7))
* **container:** update image docker.io/amir20/dozzle ( v10.4.1 ➔ v10.5.1 ) ([#388](https://github.com/DevSecNinja/truenas-apps/issues/388)) ([d589c0f](https://github.com/DevSecNinja/truenas-apps/commit/d589c0fc66e5eba07dfc2aee44f65d69d164b11e))
* **container:** update image docker.io/amir20/dozzle ( v10.5.3 ➔ v10.6.0 ) [automerge] ([#431](https://github.com/DevSecNinja/truenas-apps/issues/431)) ([09235df](https://github.com/DevSecNinja/truenas-apps/commit/09235df1e7f881427ef2fe930e63cd58153c46dc))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.3.0 ➔ 2026.5.0 ) ([#411](https://github.com/DevSecNinja/truenas-apps/issues/411)) ([7a32597](https://github.com/DevSecNinja/truenas-apps/commit/7a325978e276decb81e51332b4741d52812eb23e))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.5.2 ➔ 2026.6.0 ) [automerge] ([#472](https://github.com/DevSecNinja/truenas-apps/issues/472)) ([1eff534](https://github.com/DevSecNinja/truenas-apps/commit/1eff5344da37616f08c1c993a1c557a9e6c2e6a8))
* **container:** update image docker.io/jgraph/drawio ( 29.6.10 ➔ 29.7.11 ) ([#397](https://github.com/DevSecNinja/truenas-apps/issues/397)) ([42d3b67](https://github.com/DevSecNinja/truenas-apps/commit/42d3b678ed84adb0027eff12cbed38b6656c1de1))
* **container:** Update image docker.io/jgraph/drawio ( 29.7.12 ➔ 30.0.1 ) ([#414](https://github.com/DevSecNinja/truenas-apps/issues/414)) ([8bb1932](https://github.com/DevSecNinja/truenas-apps/commit/8bb1932545999f9bf9f472be9a0ef598b92b49a3))
* **container:** update image docker.io/library/busybox ( 1.37.0 ➔ 1.38.0 ) [automerge] ([#437](https://github.com/DevSecNinja/truenas-apps/issues/437)) ([7a98608](https://github.com/DevSecNinja/truenas-apps/commit/7a9860856d2f7ba384fa6986c605a95f84cee401))
* **container:** update image docker.io/library/mongo ( 8.2.7 ➔ 8.3.2 ) ([#412](https://github.com/DevSecNinja/truenas-apps/issues/412)) ([5e2e9fe](https://github.com/DevSecNinja/truenas-apps/commit/5e2e9fe812094e02380530eae3735dc580c5ad91))
* **container:** update image docker.io/library/postgres ( 18.3 ➔ 18.4 ) ([#417](https://github.com/DevSecNinja/truenas-apps/issues/417)) ([9a78134](https://github.com/DevSecNinja/truenas-apps/commit/9a781346f8c8f28e18f51203a3d82eb80697affa))
* **container:** update image docker.io/madnuttah/unbound ( 1.24.2 ➔ 1.25.1 ) [automerge] ([#432](https://github.com/DevSecNinja/truenas-apps/issues/432)) ([a96695d](https://github.com/DevSecNinja/truenas-apps/commit/a96695d146cd7c084fe5cb8c2aac18db148d282a))
* **container:** update image docker.io/outlinewiki/outline ( 1.6.1 ➔ 1.7.0 ) ([#389](https://github.com/DevSecNinja/truenas-apps/issues/389)) ([6efe7d3](https://github.com/DevSecNinja/truenas-apps/commit/6efe7d32e37b08bc51782d9e059d058fb80e0093))
* **container:** update image docker.io/outlinewiki/outline ( 1.7.1 ➔ 1.8.0 ) [automerge] ([#458](https://github.com/DevSecNinja/truenas-apps/issues/458)) ([e743cc9](https://github.com/DevSecNinja/truenas-apps/commit/e743cc906a0ece0a7561ad0e402b955460bcd23a))
* **container:** update image docker.io/pgautoupgrade/pgautoupgrade ( 18.3 ➔ 18.4 ) [automerge] ([#451](https://github.com/DevSecNinja/truenas-apps/issues/451)) ([9e0eef6](https://github.com/DevSecNinja/truenas-apps/commit/9e0eef66e3a3ffba76002750c8a33f2ab94af6cc))
* **container:** update image docker.io/twinproduction/gatus ( v5.35.0 ➔ v5.36.0 ) [automerge] ([#434](https://github.com/DevSecNinja/truenas-apps/issues/434)) ([a3bcbb7](https://github.com/DevSecNinja/truenas-apps/commit/a3bcbb7124fb5d8713c03dfda77ffde3f2c323b9))
* **dccd:** show last 10 log lines from each container on deploy failure ([#365](https://github.com/DevSecNinja/truenas-apps/issues/365)) ([38ef268](https://github.com/DevSecNinja/truenas-apps/commit/38ef268a153538bce85eb2e20ea15c8a0bc1323f))
* **dccd:** warn instead of error on uncommitted changes when --force is set ([#373](https://github.com/DevSecNinja/truenas-apps/issues/373)) ([9ebd13b](https://github.com/DevSecNinja/truenas-apps/commit/9ebd13ba0aec68e68d9181c621c4b0db26422afe))
* disable vendored libs in sync job in lint workflow ([7505628](https://github.com/DevSecNinja/truenas-apps/commit/7505628ca75eb98574def30590a1bd643ae78dce))
* **github-release:** update mise ( v2026.5.16 ➔ v2026.6.0 ) [automerge] ([#459](https://github.com/DevSecNinja/truenas-apps/issues/459)) ([99d1f57](https://github.com/DevSecNinja/truenas-apps/commit/99d1f57681d329faebfe8732070f51bf9ee5f696))
* **github-release:** update release devsecninja/dotfiles ( v0.1.2 ➔ v0.3.1 ) ([#384](https://github.com/DevSecNinja/truenas-apps/issues/384)) ([50cf62d](https://github.com/DevSecNinja/truenas-apps/commit/50cf62d3b2b0a0095a5a6594036d58a99de73587))
* **github-release:** update release devsecninja/dotfiles ( v0.3.1 ➔ v0.4.0 ) [automerge] ([#460](https://github.com/DevSecNinja/truenas-apps/issues/460)) ([d1fb086](https://github.com/DevSecNinja/truenas-apps/commit/d1fb086b467f1a22733ead7c0b5112f308246e49))
* **github-release:** update release getsops/sops ( v3.12.2 ➔ v3.13.0 ) ([#401](https://github.com/DevSecNinja/truenas-apps/issues/401)) ([9ba0823](https://github.com/DevSecNinja/truenas-apps/commit/9ba0823f9501ba97f1917455069d4e2ff255fa24))
* **github-release:** update release jdx/mise ( v2026.4.28 ➔ v2026.5.0 ) ([#392](https://github.com/DevSecNinja/truenas-apps/issues/392)) ([c286d98](https://github.com/DevSecNinja/truenas-apps/commit/c286d981fb6997684b91c54a15d1c81126d977cc))
* **mise:** update tool git-cliff ( 2.12.0 ➔ 2.13.1 ) ([#385](https://github.com/DevSecNinja/truenas-apps/issues/385)) ([f7965ab](https://github.com/DevSecNinja/truenas-apps/commit/f7965ab40679e004e1f917166171fab09db52f8c))
* **mise:** update tool pipx ( 1.11.1 ➔ 1.12.0 ) ([#398](https://github.com/DevSecNinja/truenas-apps/issues/398)) ([ab885b8](https://github.com/DevSecNinja/truenas-apps/commit/ab885b81c5eabc6e67e9237f393d11a1f31706e3))
* **mise:** update tool pipx ( 1.12.0 ➔ 1.13.0 ) [automerge] ([#449](https://github.com/DevSecNinja/truenas-apps/issues/449)) ([01b0ac8](https://github.com/DevSecNinja/truenas-apps/commit/01b0ac8dd62befda9232e5ac5c0a4dbe76edac0e))
* **mise:** update tool pipx ( 1.13.0 ➔ 1.14.0 ) [automerge] ([#461](https://github.com/DevSecNinja/truenas-apps/issues/461)) ([502ef0b](https://github.com/DevSecNinja/truenas-apps/commit/502ef0b450ae51f3696a2ba02592365ceedd3a6c))
* **mise:** update tool pipx:checkov ( 3.2.533 ➔ 3.3.1 ) [automerge] ([#473](https://github.com/DevSecNinja/truenas-apps/issues/473)) ([13b8e84](https://github.com/DevSecNinja/truenas-apps/commit/13b8e84b99186b6e89f169a948e69a2e2c55c4b9))
* **mise:** update tool sops ( 3.12.2 ➔ 3.13.0 ) ([#402](https://github.com/DevSecNinja/truenas-apps/issues/402)) ([e366f38](https://github.com/DevSecNinja/truenas-apps/commit/e366f386fba731807fc3299a6e18dfa52cd40834))
* **mise:** update tool sops ( 3.12.2 ➔ 3.13.1 ) [automerge] ([#421](https://github.com/DevSecNinja/truenas-apps/issues/421)) ([d0d2a92](https://github.com/DevSecNinja/truenas-apps/commit/d0d2a923694b4554a75ae403017540a6e2fe938c))
* **mise:** update tool task ( 3.50.0 ➔ 3.51.1 ) [automerge] ([#422](https://github.com/DevSecNinja/truenas-apps/issues/422)) ([f4e748a](https://github.com/DevSecNinja/truenas-apps/commit/f4e748adf45916aa76efb5fa9b19ea071d94de6f))
* **mise:** update tool trivy ( 0.70.0 ➔ 0.71.0 ) [automerge] ([#462](https://github.com/DevSecNinja/truenas-apps/issues/462)) ([832f0e8](https://github.com/DevSecNinja/truenas-apps/commit/832f0e8eca105583c43be8fd262bde405d2f1ec0))
* **mise:** update tool zizmor ( 1.24.1 ➔ 1.25.0 ) ([#413](https://github.com/DevSecNinja/truenas-apps/issues/413)) ([64f10d8](https://github.com/DevSecNinja/truenas-apps/commit/64f10d8ce11c1973ad6c1aeebd897631fb30e048))
* **mise:** update tool zizmor ( 1.24.1 ➔ 1.25.2 ) ([#418](https://github.com/DevSecNinja/truenas-apps/issues/418)) ([3a72029](https://github.com/DevSecNinja/truenas-apps/commit/3a72029122591388000e6561b0e5a42b69106b46))
* **openclaw:** add containerized service ([#335](https://github.com/DevSecNinja/truenas-apps/issues/335)) ([0409d02](https://github.com/DevSecNinja/truenas-apps/commit/0409d02289a26c4c8370954362767c43859a70bb))
* retire hadiscover and pause cloudflared ([001f731](https://github.com/DevSecNinja/truenas-apps/commit/001f731051d76a529ef1553101120b43d96a35af))


### Bug Fixes

* **bitwarden:** correct BACKUP.md link path for mkdocs strict build ([#362](https://github.com/DevSecNinja/truenas-apps/issues/362)) ([987c4f1](https://github.com/DevSecNinja/truenas-apps/commit/987c4f1b64174015c569aa7897e7418985baa6f5))
* **container:** update image docker.io/adguard/adguardhome ( v0.107.74 ➔ v0.107.76 ) [automerge] ([#426](https://github.com/DevSecNinja/truenas-apps/issues/426)) ([24a30fb](https://github.com/DevSecNinja/truenas-apps/commit/24a30fb032ba7cee1547bf2d451615546cd6fde0))
* **container:** update image docker.io/adguard/adguardhome ( v0.107.76 ➔ v0.107.77 ) [automerge] ([#452](https://github.com/DevSecNinja/truenas-apps/issues/452)) ([a1f15e5](https://github.com/DevSecNinja/truenas-apps/commit/a1f15e52f4388265ce958904e5b872682e568a34))
* **container:** update image docker.io/amir20/dozzle ( v10.5.1 ➔ v10.5.2 ) ([#393](https://github.com/DevSecNinja/truenas-apps/issues/393)) ([99c9947](https://github.com/DevSecNinja/truenas-apps/commit/99c9947caeec38b6c2ba9199273e6fa5ca24c542))
* **container:** update image docker.io/amir20/dozzle ( v10.5.2 ➔ v10.5.3 ) ([#408](https://github.com/DevSecNinja/truenas-apps/issues/408)) ([4cf69fb](https://github.com/DevSecNinja/truenas-apps/commit/4cf69fb876633f285b751883572ae836d5af1f80))
* **container:** update image docker.io/amir20/dozzle ( v10.6.0 ➔ v10.6.1 ) [automerge] ([#438](https://github.com/DevSecNinja/truenas-apps/issues/438)) ([8b7d01d](https://github.com/DevSecNinja/truenas-apps/commit/8b7d01d0127fe342e57d9f25d0d637947cbfcc42))
* **container:** update image docker.io/amir20/dozzle ( v10.6.1 ➔ v10.6.2 ) [automerge] ([#441](https://github.com/DevSecNinja/truenas-apps/issues/441)) ([58eb273](https://github.com/DevSecNinja/truenas-apps/commit/58eb2730dd0869feac4c125d758c2148c8ebf540))
* **container:** update image docker.io/amir20/dozzle ( v10.6.2 ➔ v10.6.3 ) [automerge] ([#450](https://github.com/DevSecNinja/truenas-apps/issues/450)) ([5366659](https://github.com/DevSecNinja/truenas-apps/commit/53666595c5f722719dfa134df71bf985d12db95e))
* **container:** update image docker.io/amir20/dozzle ( v10.6.3 ➔ v10.6.5 ) [automerge] ([#453](https://github.com/DevSecNinja/truenas-apps/issues/453)) ([45cb6b6](https://github.com/DevSecNinja/truenas-apps/commit/45cb6b6a09b43b8735a4bf77fabe9680241cdb9f))
* **container:** update image docker.io/cloudflare/cloudflared ( 2026.5.0 ➔ 2026.5.2 ) [automerge] ([#442](https://github.com/DevSecNinja/truenas-apps/issues/442)) ([1863fcd](https://github.com/DevSecNinja/truenas-apps/commit/1863fcd02af43f5e5385d2a4ad9c4bea7ef587cb))
* **container:** update image docker.io/jgraph/drawio ( 29.7.11 ➔ 29.7.12 ) ([#399](https://github.com/DevSecNinja/truenas-apps/issues/399)) ([281b37e](https://github.com/DevSecNinja/truenas-apps/commit/281b37e958bb6ec529ed7e3563706b1aac823ddc))
* **container:** update image docker.io/jgraph/drawio ( 30.0.1 ➔ 30.0.2 ) [automerge] ([#443](https://github.com/DevSecNinja/truenas-apps/issues/443)) ([7210b34](https://github.com/DevSecNinja/truenas-apps/commit/7210b34d3a484e197b8e18e646c3f02d4af993b5))
* **container:** update image docker.io/library/mongo ( 8.3.2 ➔ 8.3.3 ) [automerge] ([#469](https://github.com/DevSecNinja/truenas-apps/issues/469)) ([34da44d](https://github.com/DevSecNinja/truenas-apps/commit/34da44da9473c7c944d068fc4820ad8da84e2182))
* **container:** update image docker.io/outlinewiki/outline ( 1.7.0 ➔ 1.7.1 ) ([#394](https://github.com/DevSecNinja/truenas-apps/issues/394)) ([93772be](https://github.com/DevSecNinja/truenas-apps/commit/93772be1decb0b315a1a69af42c1fa7ad2fbc604))
* **container:** update image docker.io/outlinewiki/outline ( 1.8.0 ➔ 1.8.1 ) [automerge] ([#464](https://github.com/DevSecNinja/truenas-apps/issues/464)) ([5ed687c](https://github.com/DevSecNinja/truenas-apps/commit/5ed687c2f78be292ae9fbd71ffeec0bf7b077b1c))
* **dccd:** propagate CONFIG_HASH through sudo so config.sha256 recreate trigger works ([#369](https://github.com/DevSecNinja/truenas-apps/issues/369)) ([d461caa](https://github.com/DevSecNinja/truenas-apps/commit/d461caa9c6a3d169b6caf3f40733da8b2cd80781))
* **dccd:** remove sudo from ensure_sops mv/chmod ([#404](https://github.com/DevSecNinja/truenas-apps/issues/404)) ([d843382](https://github.com/DevSecNinja/truenas-apps/commit/d84338278e4c6ab02af6eac0fde0994c2e24b5e2))
* **dccd:** tolerate failed image pulls ([e421ba5](https://github.com/DevSecNinja/truenas-apps/commit/e421ba579da4383de2b7860a90034d33236dca62))
* **dccd:** use --env-file for CONFIG_HASH instead of sudo env wrapper ([#374](https://github.com/DevSecNinja/truenas-apps/issues/374)) ([cf6e469](https://github.com/DevSecNinja/truenas-apps/commit/cf6e4693ff351dc018629a860ea2f1114ed706bf))
* **dccd:** use env(1) wrapper for CONFIG_HASH (sudoers SETENV not granted on TrueNAS) ([#371](https://github.com/DevSecNinja/truenas-apps/issues/371)) ([b63fab7](https://github.com/DevSecNinja/truenas-apps/commit/b63fab7ae200b57556a174065629ebe2cd770316))
* **docs:** update host-init script usage instructions to use 'Type: Command' ([d19d117](https://github.com/DevSecNinja/truenas-apps/commit/d19d11735d0e717b161a3a4bf632bb7e0965ac36))
* enhance Avahi configuration handling to remove redundant deny-interfaces line and improve daemon restart logic ([56d2ef6](https://github.com/DevSecNinja/truenas-apps/commit/56d2ef654fe3648455f5e573e5560e1e00b5444e))
* formatting in SKILL.md for version bump table ([d17a6b9](https://github.com/DevSecNinja/truenas-apps/commit/d17a6b9697f0f5ea019d5fc94bd8c5c9a824bb86))
* **github-release:** update mise ( v2026.5.11 ➔ v2026.5.13 ) [automerge] ([#427](https://github.com/DevSecNinja/truenas-apps/issues/427)) ([ba417b7](https://github.com/DevSecNinja/truenas-apps/commit/ba417b7be16385f91514f1e6ff3541136e11d145))
* **github-release:** update mise ( v2026.5.13 ➔ v2026.5.14 ) [automerge] ([#435](https://github.com/DevSecNinja/truenas-apps/issues/435)) ([122adac](https://github.com/DevSecNinja/truenas-apps/commit/122adac9b83372451ca96784860a7b4bc0dfcf61))
* **github-release:** update mise ( v2026.5.14 ➔ v2026.5.15 ) [automerge] ([#436](https://github.com/DevSecNinja/truenas-apps/issues/436)) ([81241c5](https://github.com/DevSecNinja/truenas-apps/commit/81241c5cfe6b932aa0d67b3dede33edaa9476152))
* **github-release:** update mise ( v2026.5.15 ➔ v2026.5.16 ) [automerge] ([#444](https://github.com/DevSecNinja/truenas-apps/issues/444)) ([34df240](https://github.com/DevSecNinja/truenas-apps/commit/34df240e8d75b360cd6c456bbb1449f829dde896))
* **github-release:** update mise ( v2026.6.0 ➔ v2026.6.1 ) [automerge] ([#466](https://github.com/DevSecNinja/truenas-apps/issues/466)) ([b8045d6](https://github.com/DevSecNinja/truenas-apps/commit/b8045d632c40dd51cf0a1399e9542c5a1c488d9d))
* **github-release:** update release getsops/sops ( v3.13.0 ➔ v3.13.1 ) [automerge] ([#420](https://github.com/DevSecNinja/truenas-apps/issues/420)) ([e17c8ec](https://github.com/DevSecNinja/truenas-apps/commit/e17c8eca216372b82aa878a5bc5160cd9a8d3a2b))
* **github-release:** update release jdx/mise ( v2026.4.17 ➔ v2026.4.18 ) ([#364](https://github.com/DevSecNinja/truenas-apps/issues/364)) ([d4a8d80](https://github.com/DevSecNinja/truenas-apps/commit/d4a8d803ed60d4e45ccd4f23375696ed4bb47d84))
* **github-release:** update release jdx/mise ( v2026.4.18 ➔ v2026.4.24 ) ([#382](https://github.com/DevSecNinja/truenas-apps/issues/382)) ([c59af75](https://github.com/DevSecNinja/truenas-apps/commit/c59af750f23a9a8645a2955c2756633c3b14743e))
* **github-release:** update release jdx/mise ( v2026.4.24 ➔ v2026.4.28 ) ([#386](https://github.com/DevSecNinja/truenas-apps/issues/386)) ([764c6e7](https://github.com/DevSecNinja/truenas-apps/commit/764c6e7140b027a6ddfcdadf93779d8cfecdc240))
* **github-release:** update release jdx/mise ( v2026.5.0 ➔ v2026.5.2 ) ([#395](https://github.com/DevSecNinja/truenas-apps/issues/395)) ([dfda4d3](https://github.com/DevSecNinja/truenas-apps/commit/dfda4d337d0b7b9d4f7ea5b0958c9afdd8149dae))
* **github-release:** update release jdx/mise ( v2026.5.10 ➔ v2026.5.11 ) [automerge] ([#424](https://github.com/DevSecNinja/truenas-apps/issues/424)) ([905795b](https://github.com/DevSecNinja/truenas-apps/commit/905795baa8d2a8458feb2bf883698ecc076f6f85))
* **github-release:** update release jdx/mise ( v2026.5.2 ➔ v2026.5.3 ) ([#400](https://github.com/DevSecNinja/truenas-apps/issues/400)) ([a664bd5](https://github.com/DevSecNinja/truenas-apps/commit/a664bd5e4f261f233d4b820b8230e071de9cad57))
* **github-release:** update release jdx/mise ( v2026.5.3 ➔ v2026.5.4 ) ([#405](https://github.com/DevSecNinja/truenas-apps/issues/405)) ([cc10627](https://github.com/DevSecNinja/truenas-apps/commit/cc1062745e71e74944466cbbb49b45a630e3719b))
* **github-release:** update release jdx/mise ( v2026.5.4 ➔ v2026.5.5 ) ([#406](https://github.com/DevSecNinja/truenas-apps/issues/406)) ([6af28c9](https://github.com/DevSecNinja/truenas-apps/commit/6af28c9a14b30fe2c3cba1d83b5432bf349fabbd))
* **github-release:** update release jdx/mise ( v2026.5.5 ➔ v2026.5.8 ) ([#409](https://github.com/DevSecNinja/truenas-apps/issues/409)) ([0b2b799](https://github.com/DevSecNinja/truenas-apps/commit/0b2b799920eae9273e45559e7acc3a130a28b233))
* **github-release:** update release jdx/mise ( v2026.5.8 ➔ v2026.5.9 ) ([#416](https://github.com/DevSecNinja/truenas-apps/issues/416)) ([a39702f](https://github.com/DevSecNinja/truenas-apps/commit/a39702f36d4ebd53651726b230dc5c5e8521a456))
* **github-release:** update release jdx/mise ( v2026.5.9 ➔ v2026.5.10 ) [automerge] ([#419](https://github.com/DevSecNinja/truenas-apps/issues/419)) ([ad8ac0c](https://github.com/DevSecNinja/truenas-apps/commit/ad8ac0ccb8c475aad729c058b4b75910dfe6dd9d))
* **github-release:** update release jdx/mise ( v2026.6.1 ➔ v2026.6.3 ) [automerge] ([#470](https://github.com/DevSecNinja/truenas-apps/issues/470)) ([099954f](https://github.com/DevSecNinja/truenas-apps/commit/099954f2f3fec7edabbf6ab5f024a268a88df358))
* **grafana:** update CI token ([8f14e2c](https://github.com/DevSecNinja/truenas-apps/commit/8f14e2c4a4098d837ad518dcccf97f9e18c019c6))
* **label-sync:** point sync to existing labels.yaml config ([2cf4600](https://github.com/DevSecNinja/truenas-apps/commit/2cf460029b07b2bcd20bdd707e7dcd342d19906b))
* **mise:** regenerate lockfile with complete per-platform entries ([874b2c6](https://github.com/DevSecNinja/truenas-apps/commit/874b2c681e487e6a1082484a45f811e08eddfa88))
* **mise:** update tool docker-compose ( 5.1.3 ➔ 5.1.4 ) [automerge] ([#428](https://github.com/DevSecNinja/truenas-apps/issues/428)) ([a628364](https://github.com/DevSecNinja/truenas-apps/commit/a6283644ac231600039ee3fbbd210f94c1abdd7c))
* **mise:** update tool lefthook ( 2.1.6 ➔ 2.1.8 ) [automerge] ([#429](https://github.com/DevSecNinja/truenas-apps/issues/429)) ([c9cdc3b](https://github.com/DevSecNinja/truenas-apps/commit/c9cdc3bf33171cfb617f3706b68c3ae4ceeeafaa))
* **mise:** update tool lefthook ( 2.1.8 ➔ 2.1.9 ) [automerge] ([#445](https://github.com/DevSecNinja/truenas-apps/issues/445)) ([3c1265d](https://github.com/DevSecNinja/truenas-apps/commit/3c1265d8383318a79ce977b7c4a62e45b665d903))
* **mise:** update tool pipx:check-jsonschema ( 0.37.1 ➔ 0.37.2 ) ([#390](https://github.com/DevSecNinja/truenas-apps/issues/390)) ([b69c636](https://github.com/DevSecNinja/truenas-apps/commit/b69c636e347f6a9b11f78c50b8c985cb391380d5))
* **mise:** update tool pipx:checkov ( 3.2.521 ➔ 3.2.528 ) ([#407](https://github.com/DevSecNinja/truenas-apps/issues/407)) ([caf9ce2](https://github.com/DevSecNinja/truenas-apps/commit/caf9ce2650836cbbd0b36843c8351d7f78d55ab2))
* **mise:** update tool pipx:checkov ( 3.2.521 ➔ 3.2.529 ) ([#410](https://github.com/DevSecNinja/truenas-apps/issues/410)) ([1096f22](https://github.com/DevSecNinja/truenas-apps/commit/1096f22ed0ccdda3a6efe716e442235e4584405e))
* **mise:** update tool pipx:checkov ( 3.2.522 ➔ 3.2.525 ) ([#383](https://github.com/DevSecNinja/truenas-apps/issues/383)) ([ea10723](https://github.com/DevSecNinja/truenas-apps/commit/ea107238c4a475171e65300539b275146f5068b8))
* **mise:** update tool pipx:checkov ( 3.2.525 ➔ 3.2.526 ) ([#387](https://github.com/DevSecNinja/truenas-apps/issues/387)) ([b5631b6](https://github.com/DevSecNinja/truenas-apps/commit/b5631b6a2bfb71c7cdd9eb1e85f7f6821fc728eb))
* **mise:** update tool pipx:checkov ( 3.2.526 ➔ 3.2.527 ) ([#396](https://github.com/DevSecNinja/truenas-apps/issues/396)) ([0424a08](https://github.com/DevSecNinja/truenas-apps/commit/0424a089e5967ffd7cdc5d472ae73317c559a091))
* **mise:** update tool pipx:checkov ( 3.2.529 ➔ 3.2.530 ) [automerge] ([#446](https://github.com/DevSecNinja/truenas-apps/issues/446)) ([cb2f1ba](https://github.com/DevSecNinja/truenas-apps/commit/cb2f1ba2493b906bd9dcaf4298d5cc56460b9040))
* **mise:** update tool pipx:checkov ( 3.2.531 ➔ 3.2.533 ) [automerge] ([#454](https://github.com/DevSecNinja/truenas-apps/issues/454)) ([7570aa0](https://github.com/DevSecNinja/truenas-apps/commit/7570aa0c522920295efc1c078488ef6ab83b8eb9))
* **mise:** update tool yq ( 4.53.2 ➔ 4.53.3 ) [automerge] ([#465](https://github.com/DevSecNinja/truenas-apps/issues/465)) ([b34d884](https://github.com/DevSecNinja/truenas-apps/commit/b34d8843bd9ff478683651f265d0460417bbd069))
* **openclaw:** pass --allow-unconfigured so gateway boots before onboarding ([#366](https://github.com/DevSecNinja/truenas-apps/issues/366)) ([2eb527e](https://github.com/DevSecNinja/truenas-apps/commit/2eb527e8de736c01ebe69402ee4e111ad62f3d83))
* **openclaw:** tolerate chown failures in init container ([#370](https://github.com/DevSecNinja/truenas-apps/issues/370)) ([f1e1942](https://github.com/DevSecNinja/truenas-apps/commit/f1e19421c4322bbb4dcb6719b21477d95012d9d2))
* update host-init.sh command path and sync logic for boot-time setup on TrueNAS ([85d964b](https://github.com/DevSecNinja/truenas-apps/commit/85d964bddfb372d0ed9db144c46191e626ae2749))

## [0.21.0](https://github.com/DevSecNinja/truenas-apps/compare/v0.20.0...v0.21.0) (2026-05-03)


### ⚠ BREAKING CHANGES

* **mise:** Update tool dotenv-linter ( 3.3.0 ➔ 4.0.0 ) ([#299](https://github.com/DevSecNinja/truenas-apps/issues/299))

### Features

* **bitwarden:** add Bitwarden Lite self-hosted password manager ([#319](https://github.com/DevSecNinja/truenas-apps/issues/319)) ([6f631a2](https://github.com/DevSecNinja/truenas-apps/commit/6f631a262e8122d2d3179d86a69ed9844199a7c1))
* **bitwarden:** dedicated CSP middleware for HIBP and Duo MFA ([#324](https://github.com/DevSecNinja/truenas-apps/issues/324)) ([bd91687](https://github.com/DevSecNinja/truenas-apps/commit/bd91687edf35d0ce5eb83462f268236e25902106))
* **ci:** Harden GitHub Actions ([#346](https://github.com/DevSecNinja/truenas-apps/issues/346)) ([c32baba](https://github.com/DevSecNinja/truenas-apps/commit/c32baba0d23b09e7edd15ebbd3cacfac02191471))
* **dccd:** surface restarted containers in deploy results ([#358](https://github.com/DevSecNinja/truenas-apps/issues/358)) ([f21d462](https://github.com/DevSecNinja/truenas-apps/commit/f21d4627390861f9221d4d1958cd9969fdd24649))
* **dns:** add travel subdomain as transparent local zone ([#334](https://github.com/DevSecNinja/truenas-apps/issues/334)) ([71a249a](https://github.com/DevSecNinja/truenas-apps/commit/71a249ad15573f310e7dad43fcde78e7bfae12d8))
* **gatus:** add travel FQDN monitoring ([#359](https://github.com/DevSecNinja/truenas-apps/issues/359)) ([5c3a62b](https://github.com/DevSecNinja/truenas-apps/commit/5c3a62b178d01e56bdf1db73752be12ab1005bc8))
* **mise:** Update tool dotenv-linter ( 3.3.0 ➔ 4.0.0 ) ([#299](https://github.com/DevSecNinja/truenas-apps/issues/299)) ([70ff464](https://github.com/DevSecNinja/truenas-apps/commit/70ff4646126cfd0a257b166fe896b4dafc28c7a7))
* **mise:** update tool trivy ( 0.69.3 ➔ 0.70.0 ) ([#286](https://github.com/DevSecNinja/truenas-apps/issues/286)) ([bfe9b8e](https://github.com/DevSecNinja/truenas-apps/commit/bfe9b8e08ee509f8c0c0197b033fdb038a8f3126))
* **traefik:** suppress internal polling access logs ([#337](https://github.com/DevSecNinja/truenas-apps/issues/337)) ([c02dd52](https://github.com/DevSecNinja/truenas-apps/commit/c02dd5289cc2e7d62d071827fa4e7ee5171dbac8))
* **unbound:** restart on config changes ([#356](https://github.com/DevSecNinja/truenas-apps/issues/356)) ([1cafcce](https://github.com/DevSecNinja/truenas-apps/commit/1cafcce5e8841c764c29339ff1c02be9eea3f41a))


### Bug Fixes

* **bitwarden:** allow iOS 1Password imports through Traefik CSP ([#339](https://github.com/DevSecNinja/truenas-apps/issues/339)) ([99c4d4d](https://github.com/DevSecNinja/truenas-apps/commit/99c4d4d27b0de2bd247ab6463566132a03c13d82))
* **bitwarden:** own bitwarden-frontend network instead of declaring it external ([#321](https://github.com/DevSecNinja/truenas-apps/issues/321)) ([9d4523d](https://github.com/DevSecNinja/truenas-apps/commit/9d4523d8619bb3fee35d46a62a43784081e52dda))
* **bitwarden:** use 127.0.0.1 in healthcheck to avoid IPv6 localhost ([#322](https://github.com/DevSecNinja/truenas-apps/issues/322)) ([17db4a2](https://github.com/DevSecNinja/truenas-apps/commit/17db4a294a076664b3716000a6a13901bced2efe))
* **ci:** notify IRM on workflow_dispatch reruns ([#317](https://github.com/DevSecNinja/truenas-apps/issues/317)) ([1bc90f3](https://github.com/DevSecNinja/truenas-apps/commit/1bc90f3b0953ab89c0e39d2eec450800002ff529))
* **container:** update image docker.io/amir20/dozzle ( v10.4.0 ➔ v10.4.1 ) ([#329](https://github.com/DevSecNinja/truenas-apps/issues/329)) ([9c2f473](https://github.com/DevSecNinja/truenas-apps/commit/9c2f473b83ae25cc2d4306065ca2986f4f0047f3))
* **github-release:** update release jdx/mise ( v2026.4.16 ➔ v2026.4.17 ) ([#342](https://github.com/DevSecNinja/truenas-apps/issues/342)) ([cf36898](https://github.com/DevSecNinja/truenas-apps/commit/cf368987f1b9e97f43c9506c673ca7850457ab2c))
* **mise:** update tool pipx:checkov ( 3.2.521 ➔ 3.2.522 ) ([#360](https://github.com/DevSecNinja/truenas-apps/issues/360)) ([8a87c9a](https://github.com/DevSecNinja/truenas-apps/commit/8a87c9a1fdbd49a3b38347f220de0c56eee13d99))


### Miscellaneous Chores

* release 0.21.0 ([aab8213](https://github.com/DevSecNinja/truenas-apps/commit/aab8213e32b0a4d91f45552f5e802394b7f1179c))

## [0.20.0](https://github.com/DevSecNinja/truenas-apps/compare/v0.19.0...v0.20.0) (2026-05-01)


### Features

* **gatus:** add digitalsecurity endpoint health check ([#307](https://github.com/DevSecNinja/truenas-apps/issues/307)) ([b1b0cb9](https://github.com/DevSecNinja/truenas-apps/commit/b1b0cb9352c08ca4f03d81b720e0a2531017bd43))


### Bug Fixes

* **gatus:** update digital security body match pattern ([#310](https://github.com/DevSecNinja/truenas-apps/issues/310)) ([7a952d2](https://github.com/DevSecNinja/truenas-apps/commit/7a952d2e6e4cf87145b6b4d4797836e4cfcb6189))
* **github-release:** update release jdx/mise ( v2026.4.15 ➔ v2026.4.16 ) ([#313](https://github.com/DevSecNinja/truenas-apps/issues/313)) ([01138b8](https://github.com/DevSecNinja/truenas-apps/commit/01138b861d06989c7ee443a065778852e7402902))
* **release:** let release-please own tag + GitHub Release creation ([#312](https://github.com/DevSecNinja/truenas-apps/issues/312)) ([544a1d0](https://github.com/DevSecNinja/truenas-apps/commit/544a1d08a31d9f5c32a7392d48222c1a7155f597))

## [0.19.0](https://github.com/DevSecNinja/truenas-apps/compare/v0.18.0...v0.19.0) (2026-05-01)


### ⚠ BREAKING CHANGES

* **scripts:** log_message() has been removed from dccd.sh. All callers must use the log.sh severity helpers directly. The companion BATS test tests/dccd/unit/log_message.bats has been removed; quiet_mode.bats and edge_cases.bats updated accordingly.

### Features

* **alloy:** add prometheus.exporter.github for repo stats ([#288](https://github.com/DevSecNinja/truenas-apps/issues/288)) ([e05179b](https://github.com/DevSecNinja/truenas-apps/commit/e05179bf5513baf3a4396ba701ae7e4aa8841f15))
* **alloy:** align labels with Grafana Cloud Linux Server integration ([#296](https://github.com/DevSecNinja/truenas-apps/issues/296)) ([4d80c1e](https://github.com/DevSecNinja/truenas-apps/commit/4d80c1ed16fb1e9b75ddd0100439e78875d89cac))
* **alloy:** deploy Grafana Alloy as unified telemetry agent ([1f549b7](https://github.com/DevSecNinja/truenas-apps/commit/1f549b74cf48a29784970732c4501b64b59a2938))
* **alloy:** fall back to syslog_identifier when populating journal unit label ([#298](https://github.com/DevSecNinja/truenas-apps/issues/298)) ([6076941](https://github.com/DevSecNinja/truenas-apps/commit/60769417df2683e5139f21af633a61f9c323dbf0))
* **alloy:** scrape host systemd journal into Loki ([#294](https://github.com/DevSecNinja/truenas-apps/issues/294)) ([8fe2443](https://github.com/DevSecNinja/truenas-apps/commit/8fe24437a0053b53d5ab4b93f2dc2fa79e1052ad))
* **alloy:** scrape Postgres metrics for Immich & Outline ([#284](https://github.com/DevSecNinja/truenas-apps/issues/284)) ([5e63ee5](https://github.com/DevSecNinja/truenas-apps/commit/5e63ee567c9b62be6e23eea3e0da2b2f03b4627b))
* **alloy:** scrape Traefik /metrics endpoint ([8c9119d](https://github.com/DevSecNinja/truenas-apps/commit/8c9119df3f6b264973fe47808a23c697c79367e2))
* **alloy:** scrape Traefik /metrics endpoint (refs [#15](https://github.com/DevSecNinja/truenas-apps/issues/15)) ([e4d88b2](https://github.com/DevSecNinja/truenas-apps/commit/e4d88b2b21e838dd2e31db4282614d4dd1298522))
* **alloy:** switch to Docker Hardened Image (DHI) variant ([6f6ddf7](https://github.com/DevSecNinja/truenas-apps/commit/6f6ddf7b14f8bf723f6b7cff3f202bbe694ffffa))
* **ci:** add labels object to IRM payload for service-based routing ([#304](https://github.com/DevSecNinja/truenas-apps/issues/304)) ([ec1e4b7](https://github.com/DevSecNinja/truenas-apps/commit/ec1e4b7d82c63ceb8a8db12605860a66d8420e18))
* **ci:** consume DevSecNinja/.github notify-irm action across workflows ([#306](https://github.com/DevSecNinja/truenas-apps/issues/306)) ([e08d39b](https://github.com/DevSecNinja/truenas-apps/commit/e08d39bb19fef9f447f6c6ec9b58a28b6de5c838))
* **ci:** page Grafana IRM on lint.yml failure on main ([#300](https://github.com/DevSecNinja/truenas-apps/issues/300)) ([91fe40a](https://github.com/DevSecNinja/truenas-apps/commit/91fe40ab8429c39fe9623a1956bba77482d2ce81))
* **container:** update image docker.io/amir20/dozzle ( v10.3.1 ➔ v10.4.0 ) ([4817a89](https://github.com/DevSecNinja/truenas-apps/commit/4817a895b8cc629b30dc25b6883607a9bfc7c7ba))
* **container:** update image docker.io/amir20/dozzle ( v10.3.1 ➔ v10.4.0 ) ([#279](https://github.com/DevSecNinja/truenas-apps/issues/279)) ([be03663](https://github.com/DevSecNinja/truenas-apps/commit/be03663bf5911aded33272f26c17df49db110695))
* **dccd:** show human-readable duration in deployment summary ([a228401](https://github.com/DevSecNinja/truenas-apps/commit/a228401a27b8b517f6b1992d921d5a0eddd01e10))
* **dccd:** show human-readable duration in deployment summary ([c86a07b](https://github.com/DevSecNinja/truenas-apps/commit/c86a07b4d284c1264f1dc118a207566a2285f4a2))
* **dccd:** tolerate services with no healthcheck during --wait ([d7a8409](https://github.com/DevSecNinja/truenas-apps/commit/d7a84099077a081df4bfa6425cf75ef00aadfa10))
* improve usage of log module and exclude changelog from dprint ([#283](https://github.com/DevSecNinja/truenas-apps/issues/283)) ([0e9b1cf](https://github.com/DevSecNinja/truenas-apps/commit/0e9b1cfa5da2b376604e0e837502e0e2ec6e8869))
* **mise:** update tool age ( 1.2.1 ➔ 1.3.1 ) ([#281](https://github.com/DevSecNinja/truenas-apps/issues/281)) ([ea32586](https://github.com/DevSecNinja/truenas-apps/commit/ea325865c20a87cdc2fe78346d0345663880b605))
* **mise:** update tool bats ( 1.11.1 ➔ 1.13.0 ) ([#285](https://github.com/DevSecNinja/truenas-apps/issues/285)) ([d208e1b](https://github.com/DevSecNinja/truenas-apps/commit/d208e1bcd426e3e77a650acf8bc934f05988edcb))
* **mise:** update tool yq ( 4.52.5 ➔ 4.53.2 ) ([#292](https://github.com/DevSecNinja/truenas-apps/issues/292)) ([88da99c](https://github.com/DevSecNinja/truenas-apps/commit/88da99cc9239756de5ab521630bfb37ffa1e51d6))
* **mise:** update tool zizmor ( 1.23.1 ➔ 1.24.1 ) ([#293](https://github.com/DevSecNinja/truenas-apps/issues/293)) ([d31b621](https://github.com/DevSecNinja/truenas-apps/commit/d31b621ef5f431a14b9db8ae9194cf5f722fecbb))
* **post-create:** set global defaults for tools in VS Code extensions ([8e58ba4](https://github.com/DevSecNinja/truenas-apps/commit/8e58ba41931efd64b9d0c88033c6251e6f7d6fa7))
* **release:** adopt release-please for branch-protection-respecting bumps ([cf9a615](https://github.com/DevSecNinja/truenas-apps/commit/cf9a615ccc7d2d29135630040fa658d42d6ee52a))
* **release:** adopt release-please for branch-protection-respecting bumps ([2ed704c](https://github.com/DevSecNinja/truenas-apps/commit/2ed704c63cf156e9c41254cabefc57b47937e86d))
* **scripts:** integrate vendored log.sh logging library ([f069f6b](https://github.com/DevSecNinja/truenas-apps/commit/f069f6b59c788ad44e3676f017cc828d61eba25f))


### Bug Fixes

* **adguard:** require password on adguard-redis (closes [#189](https://github.com/DevSecNinja/truenas-apps/issues/189)) ([c781c95](https://github.com/DevSecNinja/truenas-apps/commit/c781c9547277a1a0cd939617af8703da5425da37))
* **adguard:** require password on adguard-redis (closes [#189](https://github.com/DevSecNinja/truenas-apps/issues/189)) ([8e70178](https://github.com/DevSecNinja/truenas-apps/commit/8e701782c12c7db0d275b5ec446cbfbe964cfbdc))
* **alloy:** allow socket-proxy /networks for discovery.docker ([df30683](https://github.com/DevSecNinja/truenas-apps/commit/df30683b71a965a214fd080c934509d3357f30c0))
* **alloy:** disable healthcheck on binary-only DHI image ([98ad31e](https://github.com/DevSecNinja/truenas-apps/commit/98ad31e5cf76dd866e3c2c2feec072ec104008ea))
* **alloy:** drop bogus otelcol.receiver.docker_stats component ([d1b4b5b](https://github.com/DevSecNinja/truenas-apps/commit/d1b4b5b472b334b4ed25f403c8725712db9eb2f0))
* **alloy:** drop log entries older than Loki Cloud Free's ingest window ([#295](https://github.com/DevSecNinja/truenas-apps/issues/295)) ([5fbe4f9](https://github.com/DevSecNinja/truenas-apps/commit/5fbe4f90a1bb56e7c9b5ffff98dee75e921f5846))
* **alloy:** make journal unit label transport-aware (correctly map dccd to unit=dccd) ([#301](https://github.com/DevSecNinja/truenas-apps/issues/301)) ([e33242e](https://github.com/DevSecNinja/truenas-apps/commit/e33242ec98dca5bd7891ead08ccf69a59044741a))
* **alloy:** mount ./data at /var/lib/alloy parent so remotecfg can mkdir data/ ([8f75196](https://github.com/DevSecNinja/truenas-apps/commit/8f75196326ebc37e8d9cd6543c58ed1ca8387ea5))
* **alloy:** pull DHI image from dhi.io registry, not docker.io/dhi ([0132236](https://github.com/DevSecNinja/truenas-apps/commit/0132236bb825d342fe1ad92bd1bac1422f846b24))
* **alloy:** re-enable healthcheck via /proc/net/tcp on DHI base ([1d660d8](https://github.com/DevSecNinja/truenas-apps/commit/1d660d8c5cdc6d71f0e02a83ee255db652e7cbed))
* **alloy:** rekey SOPS for svlazext + correct icon + add svlazext Traefik labels ([744afcd](https://github.com/DevSecNinja/truenas-apps/commit/744afcd3410f7121c651b077c50e661192744619))
* **alloy:** tolerate ZFS chown failures in init container ([948160e](https://github.com/DevSecNinja/truenas-apps/commit/948160e831949d94dc8e6e56374dd94a61f670bd))
* **alloy:** update secret.sops.env with new domain and metadata ([d6944fa](https://github.com/DevSecNinja/truenas-apps/commit/d6944fa80a0e4c51da2cd5e3cd10aee83ce8ca12))
* **alloy:** use bash /dev/tcp healthcheck (image has no wget/curl) ([e55c6b2](https://github.com/DevSecNinja/truenas-apps/commit/e55c6b25ad192f04d5baac01e8c5ae1c9468b36d))
* **container:** update image docker.io/adguard/adguardhome ( v0.107.73 ➔ v0.107.74 ) ([#272](https://github.com/DevSecNinja/truenas-apps/issues/272)) ([0f04f7e](https://github.com/DevSecNinja/truenas-apps/commit/0f04f7e37e526b96f96135675f67363e7961ce0a))
* **container:** update image docker.io/library/mongo ( 8.2.6 ➔ 8.2.7 ) ([#275](https://github.com/DevSecNinja/truenas-apps/issues/275)) ([40e849f](https://github.com/DevSecNinja/truenas-apps/commit/40e849f0bd9a4c4cfd898b3d89d1e4e0810d5dca))
* **dccd:** add login success flag for dhi.io to improve credential handling ([c0dbeb0](https://github.com/DevSecNinja/truenas-apps/commit/c0dbeb0c0bceb4ca7e94133f53351277e91470c3))
* **dccd:** print compose deploy_output on failure ([e35413f](https://github.com/DevSecNinja/truenas-apps/commit/e35413fcac31797215763dbedf3825653ae9a217))
* **dccd:** update login success flag handling for dhi.io to prevent silent script failures ([17e493c](https://github.com/DevSecNinja/truenas-apps/commit/17e493cb7487d0da6d4bfe69204aa9da73621834))
* **github-release:** update release jdx/mise ( v2026.4.9 ➔ v2026.4.15 ) ([#231](https://github.com/DevSecNinja/truenas-apps/issues/231)) ([7b19257](https://github.com/DevSecNinja/truenas-apps/commit/7b192576687140a28947540b7196e9d298d7de9d))
* **images:** unpin DHI image digests on multi-arch services ([b3cfb8c](https://github.com/DevSecNinja/truenas-apps/commit/b3cfb8c10b4a540cb9d323eba2578566e99cc3bc))
* **immich,outline:** silence postgres-exporter config warning ([#287](https://github.com/DevSecNinja/truenas-apps/issues/287)) ([9d78323](https://github.com/DevSecNinja/truenas-apps/commit/9d7832391c968c99a76773d195937983c5eb3a66))
* **mise:** update tool docker-compose ( 5.1.1 ➔ 5.1.3 ) ([#273](https://github.com/DevSecNinja/truenas-apps/issues/273)) ([5fa91d2](https://github.com/DevSecNinja/truenas-apps/commit/5fa91d2319191839e83efc08aaa20ab0ff54824c))
* **mise:** update tool lefthook ( 2.1.5 ➔ 2.1.6 ) ([#276](https://github.com/DevSecNinja/truenas-apps/issues/276)) ([cb90168](https://github.com/DevSecNinja/truenas-apps/commit/cb90168c735206e5d38ce783bb22bba4b38a0dfa))
* **scripts:** send log output to stderr in decrypt_and_decompress ([057d40c](https://github.com/DevSecNinja/truenas-apps/commit/057d40c3e3fd0afac52b3131c8332e9df2aa5506))
* **svlazext:** unpin DHI digests on arm64 host ([6b55797](https://github.com/DevSecNinja/truenas-apps/commit/6b55797c5010b7a21a4cf1e4f54602f14320893d))


### Performance Improvements

* **alloy:** trim active series for Grafana Cloud Free 10k budget ([#297](https://github.com/DevSecNinja/truenas-apps/issues/297)) ([a16de9f](https://github.com/DevSecNinja/truenas-apps/commit/a16de9ff7594d72f34182d33e5ea4cf2006bc0bd))

## [0.18.0] - 2026-04-29

### Bug Fixes

- **dotenv-linter**: Exclude .sops.env files from dotenv-linter checks ([`abc531d`](https://github.com/DevSecNinja/truenas-apps/commit/abc531d14695174bc6e3c2ca0d915319dfd4f821))
- **outline**: Update Redis healthcheck command to use discrete argv elements for password safety ([`9e318b3`](https://github.com/DevSecNinja/truenas-apps/commit/9e318b31e0cc742ed5a57e8ebde4a4690dc07020))
- **outline**: Update Redis healthcheck command to defer password expansion for proper execution ([`9d40971`](https://github.com/DevSecNinja/truenas-apps/commit/9d409711e3e7ab03ae8253c3cefcbfe02b3c281f))
- **gatus**: Restrict Docker IP range for gatus-frontend to prevent address conflicts ([`47aa2ed`](https://github.com/DevSecNinja/truenas-apps/commit/47aa2edf24cba5e658bbb76df325b37500b79bd1))
- **adguard**: Improve healthcheck command formatting and restrict IP range for Docker network ([`62dee9b`](https://github.com/DevSecNinja/truenas-apps/commit/62dee9b67d9e2057f9d0baa89bc965a62cf22d3d))
- **adguard**: Add CAP_KILL capability for proper signal forwarding to unbound ([`f20dab5`](https://github.com/DevSecNinja/truenas-apps/commit/f20dab56a62167b47ef81e423640449a2b7e0ad1))
- Update Redis entrypoint and format healthcheck commands in compose files ([`514af77`](https://github.com/DevSecNinja/truenas-apps/commit/514af7745c77b339c88276dfd7fce1ea366ff5b7))
- Update paths for shared environment secrets in dccd.sh and related tests ([`eb46678`](https://github.com/DevSecNinja/truenas-apps/commit/eb46678ab5e9c32e8f026dfdf7c0661e27aca025))
- **dccd**: Update paths for shared environment secrets in dccd.sh ([`c419f85`](https://github.com/DevSecNinja/truenas-apps/commit/c419f85a937212ebf97e20a3a13c876aa7b6e338))
- **dccd**: Persist core.filemode=false on first run ([`e046d16`](https://github.com/DevSecNinja/truenas-apps/commit/e046d166e44a61ec787983654ea496cf4108a5ac))
- **ci**: Handle gzip-compressed mongo dumps in backup/restore test ([`25b16f1`](https://github.com/DevSecNinja/truenas-apps/commit/25b16f15de2d13fd3a9166bae2a5e07b6c80fcf1))
- When dccd script itself is updated with a git pull, it should re-run itself ([`a4ef8bf`](https://github.com/DevSecNinja/truenas-apps/commit/a4ef8bfeb707da597fadcc7047d2574635c40706))
- **dccd**: Get_config_watch_path must not fail under set -o pipefail ([`6bd2750`](https://github.com/DevSecNinja/truenas-apps/commit/6bd27504fcdf8ebcaf0a8a3ad76994dfde16bd43))
- Use new Adblock tester fork ([`5897d66`](https://github.com/DevSecNinja/truenas-apps/commit/5897d6654579f7bac4b4981d9fb5ba2f78af182b))
- **backup**: Use psql for plain-text dump restore ([`e0d367b`](https://github.com/DevSecNinja/truenas-apps/commit/e0d367b7c9af5042b7f797a3a01b5543f4dadecb))
- **backup**: Fix GPG decryption and container file ownership ([`701a56a`](https://github.com/DevSecNinja/truenas-apps/commit/701a56a08e3648e0dbdfb9e21c62e83c533940fd))
- **backup**: Fix docker exec stdin and yamlfmt run block style ([`a52bb8a`](https://github.com/DevSecNinja/truenas-apps/commit/a52bb8a9277f1527f53caf07f9e389a5afd79baa))
- **adguard**: Let yamlfmt wrap long healthcheck string per max_line_length ([`85062a7`](https://github.com/DevSecNinja/truenas-apps/commit/85062a7447b80ddea098e552c7b78e858a42cbdc))
- **adguard**: Fix yamlfmt and dprint CI failures ([`bb54a6d`](https://github.com/DevSecNinja/truenas-apps/commit/bb54a6d96b0dc4c149b86b5fe71f5498891ea3cf))
- **backup**: Address review feedback on backup restore test script and docs ([`2bf637a`](https://github.com/DevSecNinja/truenas-apps/commit/2bf637a86c6b58aff9f8bc0f147f2202c3665fa8))
- **mise**: Update tool shfmt ( 3.13.0 ➔ 3.13.1 ) ([`b707e21`](https://github.com/DevSecNinja/truenas-apps/commit/b707e21f2e3237c4b36e8dde994dc63a8cd4ae40))
- **mise**: Update tool lefthook ( 2.1.4 ➔ 2.1.5 ) ([`5efc858`](https://github.com/DevSecNinja/truenas-apps/commit/5efc858c44521d6d807a97e51f7eacc18509ab39))
- **mise**: Update tool pipx:checkov ( 3.2.517 ➔ 3.2.521 ) ([`59048f5`](https://github.com/DevSecNinja/truenas-apps/commit/59048f5029061b278502ebd54a589a034f2a06e2))
- **dccd**: Address code review feedback on config.watch implementation ([`23510eb`](https://github.com/DevSecNinja/truenas-apps/commit/23510eb78d4e121a3519df9084c95bf9b3b6bbc8))
- **dccd**: Use xargs -r in compute_config_hash to avoid stdin on empty dir ([`71dd8bf`](https://github.com/DevSecNinja/truenas-apps/commit/71dd8bfa4025bf9357a05f0b46fb16de4be54b40))
- **dccd**: Address code review feedback on auto_login_dhi ([`e047284`](https://github.com/DevSecNinja/truenas-apps/commit/e04728416ba7957149b479b3cadf7a8bbab15b57))
- **mosquitto**: Improve hardened image comment and remove noisy entrypoint detail ([`5f688a3`](https://github.com/DevSecNinja/truenas-apps/commit/5f688a3f5ff7b5a682c86b1ded3d1e15ae680ba2))
- **adguard**: Pass remote-control config to unbound-control in flush container ([`a4fd539`](https://github.com/DevSecNinja/truenas-apps/commit/a4fd539d6484c332fa0209422997a84aec552795))
- **github-release**: Update release jdx/mise ( v2026.4.5 ➔ v2026.4.9 ) ([`8da3218`](https://github.com/DevSecNinja/truenas-apps/commit/8da32187d05136d9946d91ea30448a0c63b3165a))
- **mise**: Update tool pipx:checkov ( 3.2.513 ➔ 3.2.517 ) ([`afe4e63`](https://github.com/DevSecNinja/truenas-apps/commit/afe4e63308c55300084e2904ca792ae47bd62784))
- **adguard**: Use targeted unbound-control flush_zone instead of full Redis FLUSHDB ([`6b0ab2a`](https://github.com/DevSecNinja/truenas-apps/commit/6b0ab2a0eb864db62831d62b9f3657cee52a4539))
- **adguard**: Flush Redis DNS cache on deploy and re-enable unbound remote-control ([`70ea5cb`](https://github.com/DevSecNinja/truenas-apps/commit/70ea5cb079311e20e2c8a30badbe4374435f187f))
- Repair broken emoji and add BATS extension recommendation ([`bd64c2f`](https://github.com/DevSecNinja/truenas-apps/commit/bd64c2f25d88398be58f600a11a1308194542442))
- **dccd**: Handle edge case where img_after is empty in change detection ([`56a5786`](https://github.com/DevSecNinja/truenas-apps/commit/56a5786367db2c801790a2962179c76c4e3f1281))
- Update config-sync.yml workflow reference ([`be22d28`](https://github.com/DevSecNinja/truenas-apps/commit/be22d28526396f1105938dac0044aebe34aac616))
- Update config-sync workflow reference to latest commit ([`3182a7c`](https://github.com/DevSecNinja/truenas-apps/commit/3182a7cd2f2b269f17fa2bbd72048ddd938928e3))
- **github-release**: Update release jdx/mise ( v2026.4.3 ➔ v2026.4.5 ) ([`98519ea`](https://github.com/DevSecNinja/truenas-apps/commit/98519ea9ac84c252211501b7506d39252eb8164d))
- **dccd**: Log hint when external network is missing during deploy ([`4b25bf5`](https://github.com/DevSecNinja/truenas-apps/commit/4b25bf58f0920b376aaf6fb698b3b4a239a08ad3))
- **cloudflared**: Create hadiscover-frontend network instead of expecting it ([`14466eb`](https://github.com/DevSecNinja/truenas-apps/commit/14466ebe2334b0d7dcff27744b463ca42a316938))
- Update secret.sops.env files for HADISCOVER and TRAEFIK with new encrypted data ([`2354701`](https://github.com/DevSecNinja/truenas-apps/commit/2354701dd6110f47b9be2b5a548a390eb9f10330))
- Update aliases.sh to use bash and improve DCCD_MODE handling ([`9634308`](https://github.com/DevSecNinja/truenas-apps/commit/96343083fefa2b0b85b1bbf8245da3d7696a433b))
- Set default issue number to 0 if not provided ([`5a626c7`](https://github.com/DevSecNinja/truenas-apps/commit/5a626c7aa07b64cfb42c8aff33f1807d8f46fc48))
- Set new workflow version ([`bb5d4e0`](https://github.com/DevSecNinja/truenas-apps/commit/bb5d4e01879a9e4da365906814447fa1e6632df3))
- Update workflow reference for issue assignment ([`3d3af02`](https://github.com/DevSecNinja/truenas-apps/commit/3d3af0223063a8d993a366b264c4895cc043a34d))
- Fix issue number extraction in workflow ([`53f0f37`](https://github.com/DevSecNinja/truenas-apps/commit/53f0f37ac523f8aa50574c376e36fc122b83b1ac))
- **gatus**: Only report CD status for full deployments ([`2106f88`](https://github.com/DevSecNinja/truenas-apps/commit/2106f88fd747912bec623b160145366db7fd4add))
- **wmbusmeters**: Update log and meter paths to writable data volume ([`9fd622c`](https://github.com/DevSecNinja/truenas-apps/commit/9fd622c2468c1b37753902b68e73d008dc6f8181))
- **iot**: Fix sqlite-web entrypoint and wmbusmeters config permissions ([`6efdc88`](https://github.com/DevSecNinja/truenas-apps/commit/6efdc885b47277e4023eefd99774cb4e3e7fd257))
- **iot**: Resolve runtime permission errors after image updates ([`6527184`](https://github.com/DevSecNinja/truenas-apps/commit/6527184758e494bf74c7f284083e191615266570))
- **adguard**: Move zonemd-permissive-mode to server clause ([`25538a9`](https://github.com/DevSecNinja/truenas-apps/commit/25538a9e95398ef617cb55be64fb54adf79d7566))
- **adguard**: Fix unbound startup errors ([`ccd3e76`](https://github.com/DevSecNinja/truenas-apps/commit/ccd3e767ffce5a97006931034d28f466116aa6ea))
- **adguard**: Fix dprint table formatting in README ([`b113341`](https://github.com/DevSecNinja/truenas-apps/commit/b1133415879d74bece372004df2ef82257e26341))
- **sqlite-web**: Update sqlite-web image to ghcr and version 0.7.2 ([`0075e7e`](https://github.com/DevSecNinja/truenas-apps/commit/0075e7e0855534f12c2212b866ab9ef6c7e730c8))

### CI/CD

- **github-action**: Update action actions/upload-artifact ( v7.0.0 ➔ v7.0.1 ) (#227) ([`67f31fe`](https://github.com/DevSecNinja/truenas-apps/commit/67f31fed76418a980437c573e6683deeee7394fa))
- **github-action**: Update action mikepenz/action-junit-report ( v5.6.2 ➔ v6.4.0 ) ([`f928b7b`](https://github.com/DevSecNinja/truenas-apps/commit/f928b7bef538fec66ada86615a5110d8919e4be0))
- **github-action**: Update action actions/upload-artifact ( v4.6.2 ➔ v7.0.0 ) ([`a86250e`](https://github.com/DevSecNinja/truenas-apps/commit/a86250e6ab808bda097faa9c592ee1e93b577df1))
- Fix checkov skip format and disable config-drift in lint ([`bb1e6b2`](https://github.com/DevSecNinja/truenas-apps/commit/bb1e6b21a175f91f91dd285827178fb2397ca47e))

### Documentation

- **backup**: Fix restore procedure — gpg not openssl, psql not pg_restore ([`c85bc6c`](https://github.com/DevSecNinja/truenas-apps/commit/c85bc6ccdf47f5720024ffdf6fde153db837ac1c))
- **adguard**: Document redis-flush init container and updated startup order ([`dcb90e0`](https://github.com/DevSecNinja/truenas-apps/commit/dcb90e06e88cfe1494e0ce00188eeae25ba96659))
- Add test framework and task runner documentation ([`e3e5fc8`](https://github.com/DevSecNinja/truenas-apps/commit/e3e5fc8893a87df262862f6e1cd815ba0117b228))
- **hadiscover,cloudflared**: Update docs for Traefik routing ([`3cb9c0e`](https://github.com/DevSecNinja/truenas-apps/commit/3cb9c0e9d2d8bea6370eb364b8b9aa5587f0ce05))
- **architecture**: Fix dprint list indentation ([`fb47ae0`](https://github.com/DevSecNinja/truenas-apps/commit/fb47ae02e1a8ce7b20fb79cdf6e514e510021f5e))
- **docker**: Add image preference notes ([`d532a14`](https://github.com/DevSecNinja/truenas-apps/commit/d532a14c2bdcb1bbe3cb720b15234ef179afd465))

### Features

- Add shared secret management for services and update encryption scripts. Also fix dotenv linter ([`d56f5fe`](https://github.com/DevSecNinja/truenas-apps/commit/d56f5fe1d154fa1707315c148ec6be218fb2e70f))
- **ci**: Expand backup-restore test to mongo and sqlite3 ([`bede5df`](https://github.com/DevSecNinja/truenas-apps/commit/bede5df40e2a2f84bb8e715248534f5927e8dd75))
- **backup**: Implement automated backup restoration tester pipeline ([`6f1bff8`](https://github.com/DevSecNinja/truenas-apps/commit/6f1bff86d7ebd2abe6f3ac4df44a961bf27e7f0f))
- **container**: Update image lscr.io/linuxserver/unifi-network-application ( version-10.1.89 ➔ version-10.3.55 ) ([`8cb357c`](https://github.com/DevSecNinja/truenas-apps/commit/8cb357c0dedea412e9b5b72f066c61739a924ea2))
- **docker**: Add config.watch label for custom config path per service ([`18d18c7`](https://github.com/DevSecNinja/truenas-apps/commit/18d18c7145383d1e4f3a8592a90dc92dd1a7a020))
- **docker**: Auto-restart containers on config change via SHA256 hash label ([`e87da25`](https://github.com/DevSecNinja/truenas-apps/commit/e87da25a42cc940b2e249f3cf047aaf66e56afa5))
- **dccd**: Implement zero-downtime deploys via start-first ([`036ed40`](https://github.com/DevSecNinja/truenas-apps/commit/036ed40e43075d4dde3d0cde9c93caf075e5ab45))
- **dccd**: Add dhi.io login check and auto-login from shared SOPS credentials ([`b37d2d9`](https://github.com/DevSecNinja/truenas-apps/commit/b37d2d95db903cb8e58f71b25c902a6f13f78e16))
- **docker**: Implement hardened image variants via dhi.io ([`6ac45c8`](https://github.com/DevSecNinja/truenas-apps/commit/6ac45c8e540b726c8bc486cbeb5764754cd943c5))
- **mise**: Update tool dprint ( 0.53.2 ➔ 0.54.0 ) ([`f68f7c4`](https://github.com/DevSecNinja/truenas-apps/commit/f68f7c4a3972663265b90e9f18faf8f9c8ed0de7))
- **container**: Update image docker.io/amir20/dozzle ( v10.2.1 ➔ v10.3.1 ) ([`9414ed1`](https://github.com/DevSecNinja/truenas-apps/commit/9414ed1745bc58b71c4fcc449b8c40ea6adcc67a))
- Add Code Tester agent and code-testing skill ([`9b7095d`](https://github.com/DevSecNinja/truenas-apps/commit/9b7095d9b463a2a504880b948141cbc720012b30))
- **dccd**: Report changed/unchanged app counts in deployment summary ([`d42401d`](https://github.com/DevSecNinja/truenas-apps/commit/d42401d9e08e7f637902c56b5cbea8dacc64c56b))
- **traefik,hadiscover**: Route hadiscover-api through Traefik on svlazext ([`5d5d435`](https://github.com/DevSecNinja/truenas-apps/commit/5d5d435f9af7782000a4bfcbe2a3a8f0f8b3a55c))
- **container**: Update image docker.io/cloudflare/cloudflared ( 2025.4.2 ➔ 2026.3.0 ) ([`99450f9`](https://github.com/DevSecNinja/truenas-apps/commit/99450f9f73fa19540cd1800988221b379a546ae1))
- **cloudflared**: Add Cloudflare Tunnel and consolidate svlazextpub into svlazext ([`b4dfc67`](https://github.com/DevSecNinja/truenas-apps/commit/b4dfc677e0021898e6693dd939c7ff0dc466fe22))
- **dccd**: Add quiet mode to suppress output during execution ([`c38d973`](https://github.com/DevSecNinja/truenas-apps/commit/c38d97381d37ab99cfa2da2fc6284e90f89659e6))
- Add workflow dispatch input for issue assignment ([`3738d6d`](https://github.com/DevSecNinja/truenas-apps/commit/3738d6db93246a12b43f3fe5774bb2be32dc22fd))
- Add workflow to assign issues to CODEOWNERS ([`0adcb73`](https://github.com/DevSecNinja/truenas-apps/commit/0adcb735992021ef216d9e80ee0f61b2d417b5a9))
- **adguard**: Add Redis persistent DNS cache for Unbound via cachedb module ([`9ecc903`](https://github.com/DevSecNinja/truenas-apps/commit/9ecc9032d50599a91b348a200649bfe6336b35ac))
- **container**: Update image ghcr.io/home-assistant-libs/python-matter-server ( 7.0.1 ➔ 8.1.0 ) ([`5356b7a`](https://github.com/DevSecNinja/truenas-apps/commit/5356b7a930525774d840efcfa95831eb3f8b851d))
- **ci**: Enable workflow validation on PRs for image-security and label-sync ([`9efee13`](https://github.com/DevSecNinja/truenas-apps/commit/9efee1310749da0b72edbf10e95b886c25c8063a))
- **image-security**: Add job to close stale Renovate container issues ([`e95d415`](https://github.com/DevSecNinja/truenas-apps/commit/e95d415f14ae6f82c4ed3367153d4c68a88bb7a0))
- **mosquitto**: Update mosquitto image to version 2.1.2-alpine ([`b520830`](https://github.com/DevSecNinja/truenas-apps/commit/b5208302527b9766d15b879d6345e1f3b50fb733))
- **devcontainer**: Add GitHub Actions extension to devcontainer ([`2f9663f`](https://github.com/DevSecNinja/truenas-apps/commit/2f9663f52613cb360bd0b29878c6c9e93f7db567))
- **devcontainer**: Add EditorConfig extension ([`415ebfa`](https://github.com/DevSecNinja/truenas-apps/commit/415ebfa68e424a32661fbedca887d524d1d5453f))
- **wmbusmeters**: Update wmbusmeters image to version 2.0.0 ([`4e7e05a`](https://github.com/DevSecNinja/truenas-apps/commit/4e7e05ad073ff18f5175b893e9792c3e807f65f6))
- **container**: Update image ghcr.io/esphome/esphome ( 2025.12.7 ➔ 2026.4.0 ) ([`a46b8fe`](https://github.com/DevSecNinja/truenas-apps/commit/a46b8febd81c3e67850fff9b20f4c4a2dff23c39))
- **container**: Update image ghcr.io/blakeblackshear/frigate ( 0.15.1 ➔ 0.17.1 ) ([`aedd56e`](https://github.com/DevSecNinja/truenas-apps/commit/aedd56efb55c46b4d2d2b33e5d4cf6f0a1e5898b))
- **container**: Update image ghcr.io/devsecninja/hadiscover/backend ( 0.2.16 ➔ 0.3.0 ) ([`a39950c`](https://github.com/DevSecNinja/truenas-apps/commit/a39950cd2cf41d857ba87eacdcf34d70329c89ef))
- **container**: Update image ghcr.io/esphome/esphome ( 2025.4.1 ➔ 2025.12.7 ) ([`87af036`](https://github.com/DevSecNinja/truenas-apps/commit/87af0363fab871040019e36a8ffb38b8aa1a0dd5))

### Miscellaneous

- Update mise locks ([`9b41641`](https://github.com/DevSecNinja/truenas-apps/commit/9b416414cb50d44a71cab9cabca20a04cea871b1))
- **adguard**: Use dns.google instead of example.com for healthcheck external probe ([`b96d142`](https://github.com/DevSecNinja/truenas-apps/commit/b96d1425fc60e8b3b0a20d70f755b1493e4c7809))
- **adguard**: Comment out removed forward zones and DoT config instead of deleting ([`305614d`](https://github.com/DevSecNinja/truenas-apps/commit/305614d8bc72aa9cd4121685a59e06b06f2c4159))
- **adguard**: Migrate from Quad9 to root DNS servers ([`c1dbc85`](https://github.com/DevSecNinja/truenas-apps/commit/c1dbc85e31664d2fc2d1ebadf88ee2d4317f8c16))
- Update settings to exclude tests/libs directory from file watchers and search ([`08b879c`](https://github.com/DevSecNinja/truenas-apps/commit/08b879c78dbd84503dd89bc80cf2319ab10bc3a9))
- Improve CI triggers, lefthook globs, and gitignore for tests ([`a94b266`](https://github.com/DevSecNinja/truenas-apps/commit/a94b266ccce10c562f0ffca4bdd840cbe93b4571))
- Add go-task Taskfile with testing, linting, and deployment tasks ([`cd102ff`](https://github.com/DevSecNinja/truenas-apps/commit/cd102ffe1cbfbda9181f03a899647210fd48254a))
- Sync config files from DevSecNinja/.github ([`8f9ddd9`](https://github.com/DevSecNinja/truenas-apps/commit/8f9ddd9a406d6a9a2d0159d27cb2cad05aa7c78e))

### Other

- **adguard**: Fix yamlfmt block array style and dprint table alignment ([`5268bd3`](https://github.com/DevSecNinja/truenas-apps/commit/5268bd3f10306bcc00d49b355a8676e22c7a8cb5))
- **adguard**: Fix table alignment in README services section ([`c5d6c04`](https://github.com/DevSecNinja/truenas-apps/commit/c5d6c045067b375cd03513d0288e0664dd5f3458))
- **docs**: Fix markdown table formatting ([`3610a6c`](https://github.com/DevSecNinja/truenas-apps/commit/3610a6c1c997adb527f9649a4c433ac38fc7ff24))
- **dccd**: Add comprehensive BATS test framework ([`1a039b9`](https://github.com/DevSecNinja/truenas-apps/commit/1a039b9ecb4605f0a9e6bb963b1e781e62b05bed))

## [0.17.0] - 2026-04-17

### Bug Fixes

- **cog**: Remove unsupported filter_commits field for cog 7.0 ([`3f7d883`](https://github.com/DevSecNinja/truenas-apps/commit/3f7d88330b6baa4a48d255a2edcd36b41861b621))
- **dccd**: Skip apps with no services matching active profiles ([`f90cac4`](https://github.com/DevSecNinja/truenas-apps/commit/f90cac40ce528171cde4913233774f708696a05e))
- **mosquitto**: Add non-internal network for port publishing ([`5706874`](https://github.com/DevSecNinja/truenas-apps/commit/570687483dc79ec2aa02b100d1784a77ec45c6c1))
- **matter-server**: Restrict mDNS to LAN interface and lock down WebSocket API ([`6f770e8`](https://github.com/DevSecNinja/truenas-apps/commit/6f770e86a21dd1cb81f253e0ad38e4a14ec83436))
- **matter-server**: Replace NET_ADMIN with NET_BIND_SERVICE ([`006bf5a`](https://github.com/DevSecNinja/truenas-apps/commit/006bf5a09abe36cf3eb3b4fdc67b4a4ddcfbde75))
- Remove stderr suppression from init container chown commands ([`23336c8`](https://github.com/DevSecNinja/truenas-apps/commit/23336c8e1a211279c401e4ef8dfb960dfb41c245))
- Restore verbose chown flags across init containers ([`57755b7`](https://github.com/DevSecNinja/truenas-apps/commit/57755b7527f5320706c0d47ef8a83b6d8a33a8f3))
- **matter-server**: Drop no-new-privileges to enable mDNS capabilities ([`e1e1b58`](https://github.com/DevSecNinja/truenas-apps/commit/e1e1b587b171630741b974aed8a186509b1d8391))
- **frigate**: Increase pids_limit to 512 for thread-heavy workload ([`a6e0260`](https://github.com/DevSecNinja/truenas-apps/commit/a6e026015a808305f25c7614b64c75818d23ad27))
- Forward COMPOSE_PROFILES through sudo and optimize matter-server init ([`dab99b2`](https://github.com/DevSecNinja/truenas-apps/commit/dab99b2dc25a8e637b39d317274a18592f4911b0))
- **immich**: Chown only mount point roots to avoid slow recursive ownership ([`b3b52d1`](https://github.com/DevSecNinja/truenas-apps/commit/b3b52d1111f147b92700a20af4e6615c47b4f51b))
- Resolve frigate shm chown and mosquitto config access issues ([`ce0aae1`](https://github.com/DevSecNinja/truenas-apps/commit/ce0aae1f5e4310fbb26a262e1e3fa836b555992c))
- Iot category in homepage ([`d92a127`](https://github.com/DevSecNinja/truenas-apps/commit/d92a12754f041130aae966204b85dfa615076c32))
- Add s6-overlay caps and harden init containers against ZFS mount errors ([`a0f2bff`](https://github.com/DevSecNinja/truenas-apps/commit/a0f2bffa34d376932f1496f3ee8d4861b7be5028))
- Add DAC_OVERRIDE to init containers for ZFS volume access ([`9d32731`](https://github.com/DevSecNinja/truenas-apps/commit/9d327310f306b62871adf6c5885fd744ea1f94e1))
- Resolve runtime permission errors for IoT services ([`1ff9a44`](https://github.com/DevSecNinja/truenas-apps/commit/1ff9a44595a3c51876ddacb081df9f09c5a77d22))
- Precreate iot-backend network ([`5f1eba5`](https://github.com/DevSecNinja/truenas-apps/commit/5f1eba5841ccd8b3e4d6938c07646e3000887f6e))
- **adguard**: Add digitalsecurity subdomain exemption and remove redundant v60 forward zone ([`b01e339`](https://github.com/DevSecNinja/truenas-apps/commit/b01e339071f5a1440896a9891ddbbe3e36c4ea1f))
- **gatus**: Use dedicated health endpoints for Plex, Immich, Dozzle, and Outline ([`03d2742`](https://github.com/DevSecNinja/truenas-apps/commit/03d2742b203207555ec027114b7d488a14173546))
- **gatus**: Update Gatus URL for Radarr to include /ping ([`a8303ad`](https://github.com/DevSecNinja/truenas-apps/commit/a8303ad3f0f8e16a36b9339641f7480920c74995))
- **services**: Update Gatus URL for Lidarr, Prowlarr, and Sonarr to include /ping ([`c1b810c`](https://github.com/DevSecNinja/truenas-apps/commit/c1b810c369ec771e0747f7400c77e3f47695c0d5))
- **gatus**: Update conditions for Lidarr, Prowlarr, Sonarr, and SABnzbd services ([`ce4f9f2`](https://github.com/DevSecNinja/truenas-apps/commit/ce4f9f2c267d0dd237dd317863d66bc931c697d5))

### CI/CD

- **github-action**: Update action github/codeql-action ( v4.35.1 ➔ v4.35.2 ) ([`c343534`](https://github.com/DevSecNinja/truenas-apps/commit/c343534fe787226c892510d9304ea1eaff672955))
- Update reusable workflow SHA pins to include config-sync templates support ([`3e6bcac`](https://github.com/DevSecNinja/truenas-apps/commit/3e6bcacad8faa60437fbd934b77da4b7feaaa81c))
- Add pull-based config-sync and config-drift check ([`2b21200`](https://github.com/DevSecNinja/truenas-apps/commit/2b2120043bad8caff6a286d365ce1d518b81bd4a))
- Use centralized reusable workflows from DevSecNinja/.github ([`b5ee454`](https://github.com/DevSecNinja/truenas-apps/commit/b5ee454283d01de240540868640bc8b3b2c074f7))

### Documentation

- **architecture**: Document compose profiles and activation workflow ([`f7f40b9`](https://github.com/DevSecNinja/truenas-apps/commit/f7f40b967f943e26b101a9c9d1c2cfe4735e1e07))
- Standardize formatting in infrastructure documentation table ([`4a0ad29`](https://github.com/DevSecNinja/truenas-apps/commit/4a0ad29d7b549d2a0dddbfac1941803270dd5b02))
- Update infrastructure documentation with hardware specifications and skill reference for app retirement ([`472a199`](https://github.com/DevSecNinja/truenas-apps/commit/472a199a237e393b9b9c562c542e9696d1b4402b))
- Reorganize prompts into skills for adding and retiring Docker apps ([`7049ad3`](https://github.com/DevSecNinja/truenas-apps/commit/7049ad357783f94f8ec9e1e2c4df5d0661eb6bfd))
- Add per-service README documentation for all services ([`4cb451d`](https://github.com/DevSecNinja/truenas-apps/commit/4cb451d2a0d6859cca80721b2f2d00b596012d97))
- Update .gitignore and configuration files for MkDocs integration ([`0109147`](https://github.com/DevSecNinja/truenas-apps/commit/01091473f917f868280db3feabcd943b20d245c2))
- Add per-service READMEs with MkDocs symlink integration ([`2c8cab3`](https://github.com/DevSecNinja/truenas-apps/commit/2c8cab3fd9a104d985a6da484caf9806bedc59fb))
- Add per-service READMEs with MkDocs symlink integration ([`fa4917d`](https://github.com/DevSecNinja/truenas-apps/commit/fa4917d998565d18db9f0e7931a99b3ddef50edb))
- **commit-and-release**: Update commit workflow and message validation steps ([`bb3d5bf`](https://github.com/DevSecNinja/truenas-apps/commit/bb3d5bf27db9f16bb49522ffc68b125128d3d666))
- **agents**: Add Senior Technical Writer agent with TrueNAS and container expertise ([`2fc98a5`](https://github.com/DevSecNinja/truenas-apps/commit/2fc98a5cadaad645b999208d503cb1369f467dd7))
- Improve formatting in backup documentation for clarity on storage account settings ([`3692a51`](https://github.com/DevSecNinja/truenas-apps/commit/3692a51f73b7e052345309d3e0548b0be7f1f8f4))
- Update backup documentation to clarify WORM retention policies and dynamic IP risks ([`77bc77c`](https://github.com/DevSecNinja/truenas-apps/commit/77bc77c5c83e57e7233afd84e5d11860048cc05f))
- Clarify off-site backup limitations for TrueNAS VMs and provide recovery guidance ([`604552b`](https://github.com/DevSecNinja/truenas-apps/commit/604552bed926eb8942a4148b866c47c69946929d))

### Features

- Add host-sysctl script for TrueNAS boot-time kernel tuning ([`f12ce17`](https://github.com/DevSecNinja/truenas-apps/commit/f12ce1753fc9e9d34d49714bfcd9c3659b72158a))
- Add interactive --fix mode to dataset check script ([`b002fec`](https://github.com/DevSecNinja/truenas-apps/commit/b002feca3ccd53c1550d2ae72bf5876de058eda0))
- **homepage**: Add IoT group and move Home Assistant into it ([`944de18`](https://github.com/DevSecNinja/truenas-apps/commit/944de18a8986feb928142fb179fc634ef3d6ebcb))
- Add ZFS dataset check script for service directories ([`8820b40`](https://github.com/DevSecNinja/truenas-apps/commit/8820b40bef988a3470acc57597e3ba3c6ea1fc67))
- **frigate**: Gate behind surveillance profile for on-demand activation ([`1ead81d`](https://github.com/DevSecNinja/truenas-apps/commit/1ead81d03ba2a512a3310ffa3a3955844294c183))
- Add IoT service stack (mosquitto, esphome, frigate, matter-server, wmbusmeters, sqlite-web) ([`4566547`](https://github.com/DevSecNinja/truenas-apps/commit/4566547aa09c5cc6e4c0d37fa31dd215802062bb))
- Remove Renovate configuration files and use the central .renovate repo ([`2fbfa5d`](https://github.com/DevSecNinja/truenas-apps/commit/2fbfa5d4dc86ea6416db6c9c113b6bb7bbe0e6b7))
- Move Renovate config to separate repo ([`f322579`](https://github.com/DevSecNinja/truenas-apps/commit/f322579bd5216953e9b6d7e25c28c7c039fb7829))
- Update Renovate configuration to use new paths ([`bd0130e`](https://github.com/DevSecNinja/truenas-apps/commit/bd0130eac65c5eabc446d7bfd28bc5d6053b35a8))
- Add environment variables for Hugging Face cache and disable Xet storage backend ([`67bfdf2`](https://github.com/DevSecNinja/truenas-apps/commit/67bfdf246625c582aa9d1285f07d20a6a5d0e4d6))
- Add outbound internet requirement for immich-machine-learning service to download ML models ([`894c4d2`](https://github.com/DevSecNinja/truenas-apps/commit/894c4d2fe86fe7906c4b3fe19727f9bd41572305))
- Add hardware acceleration configurations for machine learning and update tubesync for Intel QuickSync support ([`1429d71`](https://github.com/DevSecNinja/truenas-apps/commit/1429d71381e7661f0bc90a685aad58ffd3eb532b))
- **traefik**: Create new secure headers for qbt ([`cd5ef8c`](https://github.com/DevSecNinja/truenas-apps/commit/cd5ef8cf025d6a4652babc415cf2981d1c7aaf49))

### Miscellaneous

- **version**: V0.17.0 ([`2f4e5a5`](https://github.com/DevSecNinja/truenas-apps/commit/2f4e5a5316e979c5740cce65b1ed7ad03fe1d05a))
- **cog**: Ignore 'Initial commit' in changelog and validation ([`7b61c00`](https://github.com/DevSecNinja/truenas-apps/commit/7b61c001ac53cc6c23cee574b0a6fa2db724d075))

### Refactoring

- **frigate**: Comment out unused host port mappings ([`187c736`](https://github.com/DevSecNinja/truenas-apps/commit/187c73697b9a0870be3431f2982446a6f94ba062))

## [0.16.0] - 2026-04-12

### Bug Fixes

- Update mermaid format in markdown extensions for proper rendering ([`dbe56d6`](https://github.com/DevSecNinja/truenas-apps/commit/dbe56d642d0e2e4a9190ed1eb70524f085e513d8))
- Update DOMAINNAME references to use HOMEPAGE_VAR_DOMAINNAME in services.yaml ([`45549f3`](https://github.com/DevSecNinja/truenas-apps/commit/45549f31df28f513ac330aa28560646226a91511))

### Documentation

- Update backup documentation to include additional Cloud Sync tasks and clarify container soft delete configuration ([`85172d7`](https://github.com/DevSecNinja/truenas-apps/commit/85172d7ceb1de9314d72de375f4adca21401605b))
- Enhance Cloud Sync task documentation with detailed task descriptions, transfer settings, and exclusion guidelines ([`a579ace`](https://github.com/DevSecNinja/truenas-apps/commit/a579aced4633539e730c62198f761a4b4b36e6bc))
- Update Cloud Sync task instructions to include TimeMachine exclusions and clarify snapshot usage ([`3d61141`](https://github.com/DevSecNinja/truenas-apps/commit/3d61141c886565355eb0f239b5cd8a15dc9a00ca))
- Update Cloud Sync task instructions to clarify exclusion of .zfs directories and enhance encryption settings ([`e47bd72`](https://github.com/DevSecNinja/truenas-apps/commit/e47bd725242d39f9f95ad3fb9736b45d85f9b729))
- Update backup documentation to clarify Azure Blob recovery times and lifecycle management policies ([`00f344a`](https://github.com/DevSecNinja/truenas-apps/commit/00f344a62367c5fb7ce94ab0dae0258e69564cfa))
- Update retention policy instructions for Azure blob containers to enhance clarity and detail ([`aa9cb68`](https://github.com/DevSecNinja/truenas-apps/commit/aa9cb683eebe2c247dc0ed6c87a701ff38bd8b2e))
- Enhance backup documentation with detailed steps for Azure blob container configuration and retention policies ([`e301dc5`](https://github.com/DevSecNinja/truenas-apps/commit/e301dc5b7e6fb62b8ad2dc7bdc08abced7c01442))
- Update backup documentation to correct references to 'vm-pool' and enhance clarity on Cloud Sync tasks ([`25806d0`](https://github.com/DevSecNinja/truenas-apps/commit/25806d06357a5eaf5a4032adb9362befde985706))
- Enhance Cloud Sync documentation with detailed settings for Azure Storage configuration and version-level immutability ([`53d4068`](https://github.com/DevSecNinja/truenas-apps/commit/53d40688944055a9318e94f125fd5ebace361fc2))
- Update architecture and backup documentation to include details about user home directories and dataset management ([`f3c8a24`](https://github.com/DevSecNinja/truenas-apps/commit/f3c8a249f44a7d6c7b2885e6cabab43e09be24c2))
- Update backup schedule times for scrub and S.M.A.R.T. tasks to avoid overlap ([`ae107c5`](https://github.com/DevSecNinja/truenas-apps/commit/ae107c502731e083747a14d6181c712b78d34831))
- Update replication task instructions for vm-pool to archive-pool with enhanced settings and clarify one-way replication process ([`c3d4204`](https://github.com/DevSecNinja/truenas-apps/commit/c3d42041a7ab648d47bd36c59a95278a53f2b65c))
- Update backup documentation with detailed instructions for creating the parent container dataset and configuring replication settings ([`a16ccdc`](https://github.com/DevSecNinja/truenas-apps/commit/a16ccdc606206e2ca8466e296df0c3e9a58f8d43))
- Enhance backup documentation with detailed instructions for initial snapshot verification and cleanup of old snapshots ([`96dd2f0`](https://github.com/DevSecNinja/truenas-apps/commit/96dd2f05d57ea5c4ca5735d037106446a812db67))
- Enhance backup documentation with detailed snapshot configuration and retention policies for vm-pool and archive-pool ([`de24ce1`](https://github.com/DevSecNinja/truenas-apps/commit/de24ce1e488ad77254ff06f5905bfa2d8788bc95))
- Update backup documentation to reflect pool-level snapshot settings and clarify dataset coverage ([`be895f0`](https://github.com/DevSecNinja/truenas-apps/commit/be895f0c3e533239b2d3d476ceb29d52ab4941b0))
- Update backup documentation with corrected navigation paths and enhanced security instructions for configuration file management ([`5edd54d`](https://github.com/DevSecNinja/truenas-apps/commit/5edd54d7b1e138f3c593bb947bec1855f4840e97))
- Update backup and infrastructure documentation with enhanced details on snapshot management, Azure-side ransomware protection, and dataset properties ([`2c302d6`](https://github.com/DevSecNinja/truenas-apps/commit/2c302d664fdecb2865028fd1946ec399923644e6))
- Enhance backup documentation with TrueNAS host backup procedures and system configuration export instructions ([`60f0a95`](https://github.com/DevSecNinja/truenas-apps/commit/60f0a957d34ef4c0559b8fe1186fda777865abfe))
- Add Backup Strategy documentation and link in Disaster Recovery guide ([`a649f9e`](https://github.com/DevSecNinja/truenas-apps/commit/a649f9eae934c70bef258fb2a56b0bfc72872d70))
- Update services.yaml to use correct variable syntax for DOMAINNAME ([`5161e77`](https://github.com/DevSecNinja/truenas-apps/commit/5161e77a55a912d379cb8db7ac3aca1b28266f8d))
- Update VM-LINUX.md with testing details and workflow duration ([`0c416f5`](https://github.com/DevSecNinja/truenas-apps/commit/0c416f57e9a21af98e154617e2575a1c3211364f))
- Add NAS service configuration to services.yaml ([`c6c1b93`](https://github.com/DevSecNinja/truenas-apps/commit/c6c1b933f79d3cc7e326de96dbc4d039933b1364))
- Update a-records.conf to include management network aliases and refine services.yaml structure ([`7b92fff`](https://github.com/DevSecNinja/truenas-apps/commit/7b92fffd9b20532b8cdf16a0971a595b7b7f97b5))
- Add Homelab Docs bookmark with abbreviation and icon ([`4546856`](https://github.com/DevSecNinja/truenas-apps/commit/454685695f03a875fa96f136308d290db5613738))
- Update cloud-init configuration to set locale and improve language support ([`0dabefa`](https://github.com/DevSecNinja/truenas-apps/commit/0dabefaa1d0e3de82bedcc8972065808b99c7518))

### Features

- Enhance YAML validation and custom tags in VSCode settings; add recovery objectives and architecture overview in backup documentation ([`89cfd48`](https://github.com/DevSecNinja/truenas-apps/commit/89cfd48a885884efe8bc35da93a1de1038b3b571))
- **docs**: Add contributing guidelines and infrastructure documentation ([`3558bad`](https://github.com/DevSecNinja/truenas-apps/commit/3558bad1f79413964e711ab3be39dafb7b9f1dcf))

### Miscellaneous

- **version**: V0.16.0 ([`eff35cd`](https://github.com/DevSecNinja/truenas-apps/commit/eff35cda224a45022365e519e9eb1ab8bce3f6ee))
- Update mise.lock to add checksums and URLs for yq tool platforms ([`94488df`](https://github.com/DevSecNinja/truenas-apps/commit/94488df7bb28383ea1d47fe2e161a12d199cff0d))

### Refactoring

- Remove YAML validation and custom tags from VSCode settings; add comment to mermaid extension in mkdocs configuration ([`02fceea`](https://github.com/DevSecNinja/truenas-apps/commit/02fceeaf8c6bb2790539c70e30cadcc0fc967214))
- Remove 'Per Server Consoles' section from layout in settings.yaml ([`3475323`](https://github.com/DevSecNinja/truenas-apps/commit/3475323abea7ac244fde8810b0f14ab6653ac53c))
- Reorganize bookmarks and settings by moving Security & Privacy tools to Tools section ([`0c1636c`](https://github.com/DevSecNinja/truenas-apps/commit/0c1636c08e9aca78a039ce4ccbcf0485eb2ae669))
- Reorganize bookmarks and settings for Homelab and Security & Privacy sections ([`10225aa`](https://github.com/DevSecNinja/truenas-apps/commit/10225aa43d013388ffff2fd497d19f0d73748a0e))

## [0.15.0] - 2026-04-12

### Bug Fixes

- **workflow**: Add paths to trigger on push and pull request events ([`b4d3ade`](https://github.com/DevSecNinja/truenas-apps/commit/b4d3ade2ebc390065be526a075f441286397d19f))
- **theme**: Update color palette to blue and light blue for consistency ([`cdb6163`](https://github.com/DevSecNinja/truenas-apps/commit/cdb616383c72323ddfcec2110aed80e616b86a1a))

### Documentation

- Update cloud-init configuration to enable locale settings and adjust qemu-guest-agent service management ([`1c69b6f`](https://github.com/DevSecNinja/truenas-apps/commit/1c69b6fbf16e7f654bf867d05103d79d19230ba7))
- Improve cloud-init ISO creation instructions for macOS by using a dedicated subdirectory for required files ([`b2f9ebb`](https://github.com/DevSecNinja/truenas-apps/commit/b2f9ebbc26a9e5c411034575aa644473ce31ef83))
- Simplify Debian cloud image download instructions for Linux ([`c89f4e8`](https://github.com/DevSecNinja/truenas-apps/commit/c89f4e8675be8a1a64b3f3c68b51262726580def))
- Clarify cloud-init ISO requirements and improve boot progress instructions ([`722212e`](https://github.com/DevSecNinja/truenas-apps/commit/722212e8b0e7560d2130b0966eda4abaae42f84e))
- Enable secure boot option for Linux VM creation ([`3026c04`](https://github.com/DevSecNinja/truenas-apps/commit/3026c04e64d324be7269837f260d123b7731ec98))
- Update VM-LINUX guide with clearer cloud-init seed image instructions and Debian image URLs ([`bcea070`](https://github.com/DevSecNinja/truenas-apps/commit/bcea0707350be0653655dc1c93f85d8d972c8e46))
- Update cloud-init instructions for macOS and Linux with clearer commands ([`5482cd6`](https://github.com/DevSecNinja/truenas-apps/commit/5482cd655a9c34a8f05fc101cf872fde21535ef3))
- Clarify shell requirements and streamline cloud-init seed instructions for macOS and Linux ([`9c6f152`](https://github.com/DevSecNinja/truenas-apps/commit/9c6f152653247ae3f74041b9c221977588254c94))
- Add warning and snapshot instructions to VM teardown section ([`b6bfea1`](https://github.com/DevSecNinja/truenas-apps/commit/b6bfea13943c5054ff563129be763cb07f822eff))
- Add teardown instructions for removing a Linux VM ([`c6a041b`](https://github.com/DevSecNinja/truenas-apps/commit/c6a041be5bb0b96e4a86dc2e529e949544acd50a))
- Enhance VM-LINUX guide with NTP configuration and security hardening ([`5f2372c`](https://github.com/DevSecNinja/truenas-apps/commit/5f2372cb0c242b4cc88dddac3dbd9a88d1ebf65e))
- Add timezone and locale configuration to VM-LINUX guide ([`7cadc0d`](https://github.com/DevSecNinja/truenas-apps/commit/7cadc0d767637b235dc198acba850e985a6eb899))
- Rename Debian VM Deployment guide to Linux VM Deployment ([`2b841ca`](https://github.com/DevSecNinja/truenas-apps/commit/2b841cabe26f15eb31b21f9d0c19a2f001b04cb0))
- Update VM-DEBIAN guide to change power state to poweroff and refine VM startup instructions ([`088d640`](https://github.com/DevSecNinja/truenas-apps/commit/088d640db55928584cf9c4e854c1ded8a4dc0f9e))
- Update VM-DEBIAN guide to include Debian image variable and download instructions ([`6c46b63`](https://github.com/DevSecNinja/truenas-apps/commit/6c46b633b128799680aee5ef7fe50012fb5c445d))
- Clarify instructions for monitoring VM boot progress in VM-DEBIAN guide ([`211b2a8`](https://github.com/DevSecNinja/truenas-apps/commit/211b2a8c52a1121d199038181686cf0557ebbe83))
- Add qemu-guest-agent to package list in VM-DEBIAN guide ([`42cdb21`](https://github.com/DevSecNinja/truenas-apps/commit/42cdb211244e24559ebf0f304471bdadfeee8349))
- Update VM-DEBIAN guide to include VLAN interface options and symlink confirmation for zvols ([`26a27fc`](https://github.com/DevSecNinja/truenas-apps/commit/26a27fcccb8ef2a1c46f6bae1a818f519df9bbfd))
- Enhance VM-DEBIAN guide with detailed permissions and variable declarations ([`f105a30`](https://github.com/DevSecNinja/truenas-apps/commit/f105a30fe40978e0f14115b3ac0972c33d7c19da))
- Standardize device type attributes in VM-DEBIAN guide ([`5d6e571`](https://github.com/DevSecNinja/truenas-apps/commit/5d6e57112cc832753739eca317d98bbfbd4e5bca))
- Update VM-DEBIAN guide to improve clarity and organization of provisioning steps ([`13eabfc`](https://github.com/DevSecNinja/truenas-apps/commit/13eabfc7bca850219ad0f2f3086a1402e2ccc561))
- Update VM-DEBIAN guide to clarify dataset creation and paths for VM images ([`0023944`](https://github.com/DevSecNinja/truenas-apps/commit/0023944edc6aafb4ff8240300388738ff090f0ae))
- Add guidelines for writing pasteable shell code blocks in documentation ([`309ef8b`](https://github.com/DevSecNinja/truenas-apps/commit/309ef8b99720c9735611e93dee4b6ff8f6845c0a))
- Add variable definitions for cloud-init configuration in VM-DEBIAN guide ([`92ecf69`](https://github.com/DevSecNinja/truenas-apps/commit/92ecf69d6a25290bf630ea4f90e73af4d36cf767))
- Enhance VM-DEBIAN guide with variable definitions for cloud-init configuration ([`b649137`](https://github.com/DevSecNinja/truenas-apps/commit/b649137d9796153c4c5d0504c9873e10f608f4d2))
- Clarify network configuration and deployment details in VM-DEBIAN and index guides ([`dc6a39d`](https://github.com/DevSecNinja/truenas-apps/commit/dc6a39d505b5daa3920df20f688ffbd5e0e738f2))
- Update VM-DEBIAN guide to reflect changes in VM name and paths from 'svlazdev' to 'svldev' ([`aeb114b`](https://github.com/DevSecNinja/truenas-apps/commit/aeb114b16fff8972357af1a7341ec92185f25a00))
- Update VM-DEBIAN guide with static IP and MAC address configuration details ([`72acb68`](https://github.com/DevSecNinja/truenas-apps/commit/72acb68663c3bbd2ab2500f4164653837a00fcfa))
- Enhance VM-DEBIAN guide with dprint-ignore comments for admonitions ([`ace11f0`](https://github.com/DevSecNinja/truenas-apps/commit/ace11f098cde8cbb7d8ea989f03644af02b89e13))
- Update cloud-init seed configuration with domain and security enhancements ([`ecae564`](https://github.com/DevSecNinja/truenas-apps/commit/ecae5649083b0b0d9bfd47eed0b687c38bef998f))
- Enhance Debian VM guide with cloud-init seed cleanup instructions and shell compatibility notes ([`ec81092`](https://github.com/DevSecNinja/truenas-apps/commit/ec8109251340cc6f395d1fcc27feee7750b68582))
- Add infrastructure aliases for TrueNAS and Home Assistant in A records configuration ([`7a70c56`](https://github.com/DevSecNinja/truenas-apps/commit/7a70c56fe240d1ad431d30776e82bccffb542c0e))
- Update Debian VM guide to reflect changes in zvol naming and configuration ([`bd5e89e`](https://github.com/DevSecNinja/truenas-apps/commit/bd5e89ea6e5752ede473a1a75a1b14c26690505e))
- Enhance documentation with VM and host naming conventions ([`5c766fc`](https://github.com/DevSecNinja/truenas-apps/commit/5c766fcd432cf211f7e36f101fe91f2a572d8aa2))
- Add skill for writing and maintaining documentation ([`e7e8e4b`](https://github.com/DevSecNinja/truenas-apps/commit/e7e8e4b695e6f8c2121593be52e17173be66fa71))
- Update Debian VM guide with cloud-init seed image instructions for macOS ([`e71d4f6`](https://github.com/DevSecNinja/truenas-apps/commit/e71d4f6661362cefd37608d5acb99df70abcb4a4))
- Add guide for deploying a Debian VM on TrueNAS SCALE ([`84609ef`](https://github.com/DevSecNinja/truenas-apps/commit/84609efed41bf0c17d6b5cdaccfca69cf948f1db))
- Enhance README with additional context on setup and migration experience ([`61533d7`](https://github.com/DevSecNinja/truenas-apps/commit/61533d736e88ba4ce568e1ea9d5230c42f22fc66))

### Miscellaneous

- **version**: V0.15.0 ([`32f5e1a`](https://github.com/DevSecNinja/truenas-apps/commit/32f5e1a5c2afaad0f142686eb852da950cc82df5))

## [0.14.0] - 2026-04-11

### Bug Fixes

- **theme**: Update color palette to deep purple for improved aesthetics ([`70f1b41`](https://github.com/DevSecNinja/truenas-apps/commit/70f1b41876766b6a2b44a85ac7540b51a49713f2))
- **renovate**: Update schedule and ignorePaths for improved configuration ([`3f8a211`](https://github.com/DevSecNinja/truenas-apps/commit/3f8a211ca7fc46a3cf68db0b181dd04f99e82df7))

### Features

- **endpoints**: Add homelab docs endpoint with custom conditions for monitoring ([`179aa6c`](https://github.com/DevSecNinja/truenas-apps/commit/179aa6c79dff2e8b6b77dda3c0ed04380b9de103))
- **docs**: Add MkDocs configuration and initial documentation structure ([`ca71a5d`](https://github.com/DevSecNinja/truenas-apps/commit/ca71a5d981f3c06f0203cc4f2743ed90c1ac1136))

### Miscellaneous

- **version**: V0.14.0 ([`2744da0`](https://github.com/DevSecNinja/truenas-apps/commit/2744da0e43d8f40c8d8564987dee2e9851991890))

## [0.13.1] - 2026-04-11

### Bug Fixes

- **aliases**: Enhance dccd-down function to support multiple app names and improved error handling ([`80b2930`](https://github.com/DevSecNinja/truenas-apps/commit/80b29309954649232d787887a0a58675ac1b078f))
- **adguard**: Reorder A records for improved clarity and organization ([`7975bde`](https://github.com/DevSecNinja/truenas-apps/commit/7975bde4f16e7f606f9a675cdb3d08f6a5a8db10))
- **dccd**: Enhance server mode handling and app filter validation ([`9b75568`](https://github.com/DevSecNinja/truenas-apps/commit/9b7556893b24455b5786bb29910c32e5cbaa9a3a))
- **traefik**: Add Cloudflare key with hadiscover zone permissions ([`070dbeb`](https://github.com/DevSecNinja/truenas-apps/commit/070dbeb0da9fed5d9c1ea6254b57a16ab0045d9d))
- **hadiscover**: Remove redundant healthcheck from hadiscover-api service ([`0e8aa34`](https://github.com/DevSecNinja/truenas-apps/commit/0e8aa34184fd7ba3f9dd91b9b667fe64d0093b57))
- **container**: Update image ghcr.io/devsecninja/hadiscover/backend ( 0.2.14 ➔ 0.2.16 ) ([`142c967`](https://github.com/DevSecNinja/truenas-apps/commit/142c967ba234523b765296aa1aebb736193a3871))
- **dccd**: Skip empty service directories in TrueNAS mode ([`e69b13f`](https://github.com/DevSecNinja/truenas-apps/commit/e69b13f6d31f7ce7dfd2c966be710be4affc0d52))
- Update AZURE_CLIENT_SECRET and sops metadata for consistency ([`a28b74d`](https://github.com/DevSecNinja/truenas-apps/commit/a28b74d2013a04e4636b5c44d54a04ae9179fa9c))
- Enforce read-only mounts for git-tracked config volumes to prevent runtime modifications ([`1a33ced`](https://github.com/DevSecNinja/truenas-apps/commit/1a33cedebd43010484fe3537b8c1634b55a3779b))
- Set config volume to read-only to enhance security ([`ec777b4`](https://github.com/DevSecNinja/truenas-apps/commit/ec777b45885224a76c568f3f4cca6080827b8a73))
- Clarify ownership requirements for git-tracked config directories in init container documentation ([`ada590b`](https://github.com/DevSecNinja/truenas-apps/commit/ada590bd092da86c3ef2a2c4dc340b46f69b80f0))
- Update forward auth address to use internal service URL because Treafik needs server-side reach to auth ([`0ef7c9c`](https://github.com/DevSecNinja/truenas-apps/commit/0ef7c9cb5560c1a041099e275e26618a2f794919))

### Features

- **dccd**: Reorder Traefik deployment to ensure it joins external networks last ([`d80cfa9`](https://github.com/DevSecNinja/truenas-apps/commit/d80cfa9c14c97f18c58e5175959c8fc195995a72))
- **hadiscover**: Add hadiscover service with initialization and API components ([`542a29d`](https://github.com/DevSecNinja/truenas-apps/commit/542a29d0f826f9941263eeb5d3be9271b5bbbfcd))
- **gatus**: Comment out DNS endpoint tests and add TODO for fixing internal and external resolution paths ([`a103737`](https://github.com/DevSecNinja/truenas-apps/commit/a1037371cb6bd55c59c495c8e78b35ed5d3446e9))
- **gatus**: Remove DNS resolver configuration from V60 endpoint - hope this fixes context deadline exceeded error ([`781ae16`](https://github.com/DevSecNinja/truenas-apps/commit/781ae16f4b1320499e7b459644168127a92beeb8))
- **adguard**: Exempt v60 subdomain from static zone for forward-zone resolution ([`1dae8f6`](https://github.com/DevSecNinja/truenas-apps/commit/1dae8f6b0f57d38d023de5ddeb7e20a9b90f7af3))
- **gatus**: Update HTTP status conditions for external endpoints ([`e63a9ad`](https://github.com/DevSecNinja/truenas-apps/commit/e63a9adec600a3ff9e46c6cffa4b13e46586289d))
- **adguard**: Add public IP variable for external access ([`e58c09e`](https://github.com/DevSecNinja/truenas-apps/commit/e58c09e2dd2147b0058f9fc5ff8ea3b899dcc758))
- **gatus**: Add DNS resolver configuration for external endpoints ([`12ee3c8`](https://github.com/DevSecNinja/truenas-apps/commit/12ee3c84283bce7b7eb023a801466e4e6a5ec561))
- **gatus**: Update endpoint conditions and add client redirect handling for external services ([`f39a0c1`](https://github.com/DevSecNinja/truenas-apps/commit/f39a0c125484b299d4230e91a46852a55331c47b))
- **gatus**: Update conditions and URLs for health checks in multiple services ([`974f09b`](https://github.com/DevSecNinja/truenas-apps/commit/974f09bbdd6810d70545eb54c42447aef428f5f9))
- **traefik**: Add monitoring entrypoints for unifi and unifi-guest services ([`9c24ae0`](https://github.com/DevSecNinja/truenas-apps/commit/9c24ae063d54ecb11d92bad7fd79b4e186f6d8d3))
- **services**: Add monitoring entrypoints for Gatus in multiple services ([`7ab1b1e`](https://github.com/DevSecNinja/truenas-apps/commit/7ab1b1e9b201b3076a4d61c59dce84b0dd26ee32))
- **aliases**: Enhance dccd-app to support multiple app deployments ([`9e025b3`](https://github.com/DevSecNinja/truenas-apps/commit/9e025b388c61c80adb64a33bd177dda98d589a24))
- **traefik**: Add entrypoints for multiple services to enhance routing ([`15b8cb7`](https://github.com/DevSecNinja/truenas-apps/commit/15b8cb739a940c337d86e0d6f1387606a0b7c1af))
- **traefik**: Add entrypoints for Dozzle, Drawio, and Echo Server routers ([`c2c84ed`](https://github.com/DevSecNinja/truenas-apps/commit/c2c84ed5ac059e04fadd847cebbb4e429e264f6a))
- **aliases**: Add cleaning functions for Docker containers, images, volumes, and networks ([`4df9438`](https://github.com/DevSecNinja/truenas-apps/commit/4df9438ddb68a8dc94182c00401bbc9c803d996e))
- Update Gatus URLs to use static IP for improved reliability across services ([`c2dcff9`](https://github.com/DevSecNinja/truenas-apps/commit/c2dcff9d91ed892a9f898ea1f1b2f07b1c287b4b))
- Update Gatus URLs to use static IP for improved reliability ([`22964ae`](https://github.com/DevSecNinja/truenas-apps/commit/22964aeec87dab438e6788a73075cfdabf1d5acf))
- **openspeedtest**: Retire OpenSpeedTest service ([`2cf043c`](https://github.com/DevSecNinja/truenas-apps/commit/2cf043cf9815dd60b0e293222ab1786140178189))
- **dccd**: Add app retirement mechanism with auto-cleanup ([`d137a22`](https://github.com/DevSecNinja/truenas-apps/commit/d137a2201c5e040994112d14042f9492a874d302))
- Add Gatus monitoring configuration for multiple services with specific headers ([`d9e67be`](https://github.com/DevSecNinja/truenas-apps/commit/d9e67bec9054b791b6650d785e9f93a349d60324))
- Add Gatus monitoring for various services with internal entrypoint configuration ([`c8d1932`](https://github.com/DevSecNinja/truenas-apps/commit/c8d1932cd095d5210026cda0dfc09617b5ed6c5c))
- Add COOKIE_NAME_PREFIX environment variable for server-specific cookie naming ([`e12361f`](https://github.com/DevSecNinja/truenas-apps/commit/e12361f41e933cfb5f4bdbeff858d497e0006cdd))
- Add option to update keys on existing encrypted files in generate-sops-rules script ([`572ecf6`](https://github.com/DevSecNinja/truenas-apps/commit/572ecf672a62075cae9d7276d4c2e0b451476442))
- Enhance secret management and server-specific configurations for traefik-forward-auth ([`a1f45d3`](https://github.com/DevSecNinja/truenas-apps/commit/a1f45d375f9b0d4955d61132ae749fe96cb87605))
- Update forward auth address to use domain variable for improved flexibility ([`48270ca`](https://github.com/DevSecNinja/truenas-apps/commit/48270ca126066c6d33261a4a39f7d8cc59f54bf0))
- Log total execution time in update_compose_files function ([`a733547`](https://github.com/DevSecNinja/truenas-apps/commit/a73354738282aa51b63c637a3be973a7cde93bef))
- Update endpoints for traefik-ext and adguard-ext with new conditions and URLs ([`a451162`](https://github.com/DevSecNinja/truenas-apps/commit/a4511620c2979abe3108b9b9b3154032da5ea7eb))
- Add svlazext A record and create compose override for AdGuard service ([`d25f770`](https://github.com/DevSecNinja/truenas-apps/commit/d25f7706606e43c87b206d34f22dad3f5dc73270))
- Refactor aliases.sh for improved environment detection and script execution ([`596b329`](https://github.com/DevSecNinja/truenas-apps/commit/596b3291ae58308592c6e2421d4527c009008cad))
- Add SVLAZEXT A record and update Gatus configuration for new endpoint ([`1d39eb2`](https://github.com/DevSecNinja/truenas-apps/commit/1d39eb2a4d6b03f299ef90d1c8b2317bcb8ade96))
- Configure static IP addresses for adguard services and update DNS settings ([`9d4236e`](https://github.com/DevSecNinja/truenas-apps/commit/9d4236e1de3070a2637721d509bfcd883fa5521c))
- Update autoMerge and packageRules for improved dependency management and security ([`d4cf421`](https://github.com/DevSecNinja/truenas-apps/commit/d4cf4219396411ccb0e19891bb1eab21553d602f))
- Enhance deployment logic to trigger updates on fresh servers with no running containers ([`06e84ab`](https://github.com/DevSecNinja/truenas-apps/commit/06e84ab47c98e56d8aa06b7e1d54537ffedf7d35))
- Update aliases.sh and dccd.sh for improved user instructions and ownership checks ([`2d8705c`](https://github.com/DevSecNinja/truenas-apps/commit/2d8705c1665d1bc03883c650d1527943e72e966d))
- **mise**: Update tool yq ( 4.45.4 ➔ 4.52.5 ) ([`fe6d279`](https://github.com/DevSecNinja/truenas-apps/commit/fe6d2792a8a384a6386cfc3807df65b37180923f))
- **mise**: Update tool pipx:check-jsonschema ( 0.33.0 ➔ 0.37.1 ) ([`4cf3edb`](https://github.com/DevSecNinja/truenas-apps/commit/4cf3edb445e7b8331182b50ed26a76cd8bc7cc2a))
- Update devcontainer configuration and add post-create script for environment setup ([`b1f12d6`](https://github.com/DevSecNinja/truenas-apps/commit/b1f12d6c8270344fbb7f5685a1f44a99aa5e90a5))
- Update encrypted secrets for various services in the environment configuration files to include new hosts ([`3b8f72f`](https://github.com/DevSecNinja/truenas-apps/commit/3b8f72f65783d968f0833bfd6d03c066e6c542d0))
- Add SOPS_AGE_KEY_FILE to remote environment in devcontainer configuration ([`18b67a4`](https://github.com/DevSecNinja/truenas-apps/commit/18b67a43b92e5eb8aa6d765be32b150b94248a44))
- Enhance SOPS rules generation and update documentation ([`5513590`](https://github.com/DevSecNinja/truenas-apps/commit/55135908b5ec088a35ece146398cee9905341657))
- Update multi-server deployment documentation and validation logic ([`c21dd18`](https://github.com/DevSecNinja/truenas-apps/commit/c21dd18a542241fe45b324626656d9dd83e7b0d2))
- Update .gitignore to ignore all key files ([`40b8b8f`](https://github.com/DevSecNinja/truenas-apps/commit/40b8b8f2925736ae45b6a2c2ef0759e7b04dfee5))
- Add age tool configuration and update mise.lock ([`6179948`](https://github.com/DevSecNinja/truenas-apps/commit/617994820ceee04bf6317d6d8ffef5e660c855d1))
- Add multi-server deployment support ([`d691bf5`](https://github.com/DevSecNinja/truenas-apps/commit/d691bf56db556c64e8601184e5a08a260bd1f290))
- **settings**: Add git post-commit command to sync changes ([`ee22d32`](https://github.com/DevSecNinja/truenas-apps/commit/ee22d326c8540524637333abaac7b5d7dc8e5852))
- **mcp**: Update GitHub MCP server configuration and remove deprecated settings ([`b50dc77`](https://github.com/DevSecNinja/truenas-apps/commit/b50dc7744f9a373e2374b0b5fda522194d402f1f))
- **CODEOWNERS**: Add default code owner for pull request reviews ([`dee7f43`](https://github.com/DevSecNinja/truenas-apps/commit/dee7f430735e97579253f83179bc21e9f55cfad9))
- **mcp**: Add microsoft-learn server configuration ([`d140599`](https://github.com/DevSecNinja/truenas-apps/commit/d140599e803da0596854f6f239d04a4948dc50b6))

### Miscellaneous

- **version**: V0.13.1 ([`1f7d33e`](https://github.com/DevSecNinja/truenas-apps/commit/1f7d33ee19aa09a257089101455f7d318cb44f25))

### Refactoring

- Update init container guidelines to prevent chown on git-tracked directories and improve ownership checks ([`1f040d2`](https://github.com/DevSecNinja/truenas-apps/commit/1f040d2ffdf654aaec1aab43ce83e2ca1e9a06bb))
- Streamline alerting and endpoint configurations by removing unused client settings and consolidating defaults ([`3d3b092`](https://github.com/DevSecNinja/truenas-apps/commit/3d3b092aeefbb3447ed979ce00a8a434adce20fb))

## [0.13.0] - 2026-04-09

### Bug Fixes

- **container**: Update image docker.io/jgraph/drawio ( 29.6.5 ➔ 29.6.10 ) ([`bb1c248`](https://github.com/DevSecNinja/truenas-apps/commit/bb1c2489432155d6384e99688fc20453bf1504be))
- **container**: Update image ghcr.io/alexta69/metube ( 2026.04.03 ➔ 2026.04.09 ) ([`e488c74`](https://github.com/DevSecNinja/truenas-apps/commit/e488c743ee9c1f5c0e1890069c5326ed3da3c2b7))
- **README**: Reorder app list and organization in services section ([`213dc49`](https://github.com/DevSecNinja/truenas-apps/commit/213dc498208837098b109e4d107472570ab8a417))

### Documentation

- **release**: Update prerequisites and add instructions for syncing before release ([`9c7aa37`](https://github.com/DevSecNinja/truenas-apps/commit/9c7aa37486ca2d6a7ff69a1eb417d3dd6c7c2b34))

### Features

- **outline**: Disable email login and update SMTP security settings ([`a0c906a`](https://github.com/DevSecNinja/truenas-apps/commit/a0c906ad5c88aff520ee82a792fc31fe8154b0ec))
- **home-assistant**: Add template files for configuration, automations, scripts, and scenes ([`7a14392`](https://github.com/DevSecNinja/truenas-apps/commit/7a14392ecb9823b43239d5b0d5c8ed2300271ccf))
- **container**: Update pgautoupgrade image to version 18.3-alpine ([`4c07223`](https://github.com/DevSecNinja/truenas-apps/commit/4c072238744b8bd8c270ee25ba87feeec8be1c0d))
- **container**: Update image ghcr.io/meeb/tubesync ( v0.16.3 ➔ v0.17.1 ) ([`be53613`](https://github.com/DevSecNinja/truenas-apps/commit/be536130e3e8127767db475a4065206d07940db1))
- **container**: Update image docker.io/library/postgres ( 16.10 ➔ 18.3 ) ([`c79c6b9`](https://github.com/DevSecNinja/truenas-apps/commit/c79c6b97ed0c832227e655b849ac091d41abbb2f))
- **container**: Update image docker.io/outlinewiki/outline ( 0.87.4 ➔ 1.6.1 ) ([`103ae64`](https://github.com/DevSecNinja/truenas-apps/commit/103ae64686b87778dfbb7c10b7644ad0d2f5b67d))
- **container**: Update image docker.io/pgautoupgrade/pgautoupgrade ( 16 ➔ 17 ) ([`3832bb9`](https://github.com/DevSecNinja/truenas-apps/commit/3832bb9f7a78d397bd8f7e3c47fca2c2ee86afa9))
- **home-assistant**: Add initialization service and base configuration for first deploy ([`4eea5ef`](https://github.com/DevSecNinja/truenas-apps/commit/4eea5ef15d1c38822e48ae9fc73e0ea54f458868))
- **container**: Update image docker.io/library/redis ( 8.2.1 ➔ 8.6.2 ) ([`da122eb`](https://github.com/DevSecNinja/truenas-apps/commit/da122eb0ae77876ae5e14ba563192414ed48e223))
- **dccd**: Ensure decryption occurs in decrypt-only mode regardless of new commits ([`d58e998`](https://github.com/DevSecNinja/truenas-apps/commit/d58e9982ccebf9aad76c7a57e611f15310742f5b))
- **outline**: Update Redis configuration to improve session handling and security ([`e9ae85a`](https://github.com/DevSecNinja/truenas-apps/commit/e9ae85aaf785735f75ee7ba9a84d0c6a93ff0277))
- **dccd**: Enhance decrypt-only mode to perform a git sync before decrypt ([`8e8af2a`](https://github.com/DevSecNinja/truenas-apps/commit/8e8af2a5e597351b2af98c56ae6864f04abed032))
- **dccd**: Add decrypt-only option for SOPS-encrypted env files ([`ffb739e`](https://github.com/DevSecNinja/truenas-apps/commit/ffb739e52df0f963e5274d409c05a90e837858ba))
- **dccd**: Add validation for Docker Compose files before deployment ([`aac1f22`](https://github.com/DevSecNinja/truenas-apps/commit/aac1f22c00051248986e13be485ff275eca8c560))
- **outline**: Add Outline service with initial configuration and secrets ([`3946bf1`](https://github.com/DevSecNinja/truenas-apps/commit/3946bf12a30407c19a8b135ac3289f4f9a2f3c72))
- **home-assistant**: Update service configuration to support s6-overlay and DHCP watcher integration ([`a3ac6b8`](https://github.com/DevSecNinja/truenas-apps/commit/a3ac6b8f6cc6a05d2013ee72afd02d2b20e8a9d6))
- **openspeedtest**: Add OpenSpeedTest-specific middleware and update Traefik configuration ([`a26fa84`](https://github.com/DevSecNinja/truenas-apps/commit/a26fa8490b2b5ed1640f13b50ef71f91c13de678))
- **home-assistant**: Add Home Assistant service and update configurations ([`e32ff03`](https://github.com/DevSecNinja/truenas-apps/commit/e32ff0329b8e1f23b4e788360e6f573e34b7a4f3))

### Miscellaneous

- **version**: V0.13.0 ([`ae7a4c0`](https://github.com/DevSecNinja/truenas-apps/commit/ae7a4c0eecbce4f21e7e332ddbebce670b06ade1))

## [0.12.0] - 2026-04-08

### Bug Fixes

- **prompt**: Clarify instructions for adding app subdomains in A records ([`2ddd46a`](https://github.com/DevSecNinja/truenas-apps/commit/2ddd46a5ba9e20f452ee56739bc59484b38e75b6))
- **adguard**: Update A records for draw, excalidraw, and speedtest to point to SVLNAS ([`72e01c3`](https://github.com/DevSecNinja/truenas-apps/commit/72e01c36da6bf72e517944d527de14b412662fdf))
- **excalidraw**: Update healthcheck command from wget to curl for improved reliability ([`225c1a3`](https://github.com/DevSecNinja/truenas-apps/commit/225c1a32fbd52865b56a12fccb0c019020d07388))

### Documentation

- Add guide for writing Conventional Commit messages and creating releases ([`088a3e0`](https://github.com/DevSecNinja/truenas-apps/commit/088a3e00b93eeed19ce334981af103f5218aedb9))

### Features

- **container**: Update image docker.io/jgraph/drawio ( 29.3.6 ➔ 29.6.5 ) ([`b056b96`](https://github.com/DevSecNinja/truenas-apps/commit/b056b96204a88d59a527c3f5c4e34c68c752c0a3))
- **traefik**: Add frontend services for Excalidraw, OpenSpeedTest, Draw.io, and TubeSync ([`441f1a0`](https://github.com/DevSecNinja/truenas-apps/commit/441f1a0b4f48ea11ea3a145ccec48fee42481d40))
- **openspeedtest**: Add OpenSpeedTest service configuration and secrets management ([`f5a22f1`](https://github.com/DevSecNinja/truenas-apps/commit/f5a22f1a85f6156b09b98be32fdda35c1faab199))
- **excalidraw**: Add Excalidraw service configuration and secrets management ([`19f9a1b`](https://github.com/DevSecNinja/truenas-apps/commit/19f9a1be962dcb742a67ee674439926df13da97a))
- **drawio**: Add Draw.io service configuration and secrets management ([`80dc4c7`](https://github.com/DevSecNinja/truenas-apps/commit/80dc4c7bb2f57b5fd4cf668c2417b369cd9e98e6))
- **tubesync**: Add new service configuration and secrets management ([`a0cb6ae`](https://github.com/DevSecNinja/truenas-apps/commit/a0cb6ae0037144abd36ba9410898d2ac9655f34f))

### Miscellaneous

- **version**: V0.12.0 ([`38a1d9f`](https://github.com/DevSecNinja/truenas-apps/commit/38a1d9fca6fd1d3ff21b9cf2576a176cee3fa8e8))

## [0.11.0] - 2026-04-08

### Bug Fixes

- **cog**: Limit changelog to v0.10.0 onwards ([`eb165bd`](https://github.com/DevSecNinja/truenas-apps/commit/eb165bd5557d4834fc78b75c1e2fddc049621d42))
- **aliases**: Update dps alias to include sorting of container health status ([`d90a252`](https://github.com/DevSecNinja/truenas-apps/commit/d90a25234aef07f6c7813b32c0676c85f6da72ee))
- **compose**: Add arr-stack-backend service to the arr-egress network configuration ([`69af754`](https://github.com/DevSecNinja/truenas-apps/commit/69af754c7685781995a8083deeaf50cb8701ee0f))
- **arr**: Simplify arr stack networking ([`0ae6489`](https://github.com/DevSecNinja/truenas-apps/commit/0ae6489dbf0b4f865db13e393641993722826023))
- **compose**: Update arr-stack-backend network configuration to use bridge driver and set internal access ([`25352d2`](https://github.com/DevSecNinja/truenas-apps/commit/25352d2283dbd68c6710e7d92992b73da0fd9530))

### CI/CD

- Add automated release pipeline with git-cliff and cog ([`ad21f02`](https://github.com/DevSecNinja/truenas-apps/commit/ad21f0270f2d56d78927b88004b438800b5f0935))

### Features

- **pre-commit**: Add sops-encryption-check command to validate SOPS encryption ([`3ee414d`](https://github.com/DevSecNinja/truenas-apps/commit/3ee414d14dbf0c067142c6613eb11c6f0354e2c8))
- **arr**: Add the rest of the arr stack (excl. Traefik networks) ([`c9f69b0`](https://github.com/DevSecNinja/truenas-apps/commit/c9f69b08eed8fdcbb6ad3bc6911805c94ac442ef))

### Miscellaneous

- **version**: V0.11.0 ([`c50266d`](https://github.com/DevSecNinja/truenas-apps/commit/c50266d6950fd436f8c5775aadd76d3b343b423d))

## [0.10.0] - 2026-04-07

### Bug Fixes

- **renovate**: Refine update timing policy for GitHub Actions and clarify auto-merge requirements ([`74ea41c`](https://github.com/DevSecNinja/truenas-apps/commit/74ea41c7e52ec065ab53aff597f8c08bff4fb3c9))
- **renovate**: Update package rules for dependency management and improve configuration clarity ([`8f3990b`](https://github.com/DevSecNinja/truenas-apps/commit/8f3990b7f08c1a35497136d89f11c96c909dc3c9))
- **mise**: Add cocogitto tool and update version to 7.0.0 in configuration ([`c38aa9f`](https://github.com/DevSecNinja/truenas-apps/commit/c38aa9f41fea5bbe0b235fc17bcfa59a67c9e1db))
- **database**: Update gatus-db restart policy to on-failure with max attempts for improved stability ([`a275c43`](https://github.com/DevSecNinja/truenas-apps/commit/a275c43ed32cdb70498607f6f303833b501274a9))
- **services**: Update restart policy to on-failure with max attempts for improved stability ([`eda58e2`](https://github.com/DevSecNinja/truenas-apps/commit/eda58e2f602500e4b542444d843304b8a2e77419))
- **immich**: Update mobile app endpoint and OAuth configuration for improved authentication flow ([`686377f`](https://github.com/DevSecNinja/truenas-apps/commit/686377f719d87093caa7470552398dabb41c015d))
- **dccd**: Enhance Gatus reporting with DNS resolution and improved error logging ([`dfe1c61`](https://github.com/DevSecNinja/truenas-apps/commit/dfe1c6124b0d2b6260a633302831cbe7fe309c30))
- **echo-server,metube**: Update restart policy to on-failure with max attempts ([`c53333d`](https://github.com/DevSecNinja/truenas-apps/commit/c53333d4c468a95f15d152ecb68b9bc830e3dc63))
- **gatus**: Update alert configurations to enable custom alert types and correct DNS endpoint URLs ([`12f7af3`](https://github.com/DevSecNinja/truenas-apps/commit/12f7af3bfc9fb4e7c64ab739f43172ef527ad6d4))
- **immich**: Add App Roles configuration for admin/user assignment via Entra token ([`e64d174`](https://github.com/DevSecNinja/truenas-apps/commit/e64d1745cd0eb8143ca8e76df8bd4e454e680e17))
- **immich**: Update roleClaim in OAuth configuration from 'immich_role' to 'roles' ([`85c468a`](https://github.com/DevSecNinja/truenas-apps/commit/85c468a09cf7d806d99fcada0f71114b225c4a33))
- **immich**: Enable autoLaunch for OAuth and disable password login ([`a7b103e`](https://github.com/DevSecNinja/truenas-apps/commit/a7b103ebbc14b099dea29a8778b62aa10826d26a))
- **gatus**: Update DNS server references to use IP_ROUTER for endpoint configurations ([`dfd6888`](https://github.com/DevSecNinja/truenas-apps/commit/dfd68881b55d2c1f785606a99a2df4503a446c40))
- **dccd**: Enhance Gatus DNS server handling with fallback mechanism ([`572571d`](https://github.com/DevSecNinja/truenas-apps/commit/572571d2869f65561073618096f26b7fdb58d2bf))
- **immich**: Streamline ownership handling in Docker Compose and update README for storage layout ([`0f34ffa`](https://github.com/DevSecNinja/truenas-apps/commit/0f34ffa9ce61db71e31692562b44372c3c628051))
- **immich**: Improve ownership handling in init script and documentation ([`eb04c20`](https://github.com/DevSecNinja/truenas-apps/commit/eb04c2018455b8a5c011efa455e1fe12f62740d9))
- **immich**: Correct comment formatting in configuration template ([`72957a5`](https://github.com/DevSecNinja/truenas-apps/commit/72957a562d54a5344cb34c341e258f1b6e7602f0))
- **gatus**: Optimize config file copy to avoid unnecessary overwrites ([`47ea6ff`](https://github.com/DevSecNinja/truenas-apps/commit/47ea6ff711c007035d4b832a49f79bdb25587206))
- **radarr**: Correct environment variable name for stable MAC address in compose file ([`c32bbe5`](https://github.com/DevSecNinja/truenas-apps/commit/c32bbe538c711d9f767f0c1d07eb5a1b95705a5d))
- **adguard**: Disable unbound remote control for now ([`85ef623`](https://github.com/DevSecNinja/truenas-apps/commit/85ef62360a32c69db469e307a9c3590939740e47))
- **adguard**: Update A records to point to SVLNAS for various services ([`7f0d59d`](https://github.com/DevSecNinja/truenas-apps/commit/7f0d59da15ee29a983c4bbcf6e010746780d0e2a))
- **plex**: Update setup instructions for enabling Remote Access and specifying public port ([`fdc3709`](https://github.com/DevSecNinja/truenas-apps/commit/fdc37099c375f89e74ef3aebeea17c01eda69e76))
- **dccd**: Remove unnecessary ownership restoration code in update_compose_files function ([`36c3af1`](https://github.com/DevSecNinja/truenas-apps/commit/36c3af140de2d6120d7953884611ad4d4153983c))
- **adguard**: Add Cloudflare DNS addresses to AdGuard configuration ([`d18518e`](https://github.com/DevSecNinja/truenas-apps/commit/d18518e3dd5b72a6eb68019fbe0fedb8cdab98e1))
- **plex**: Update backup directory configuration in Plex settings and volume mounts ([`a7ab321`](https://github.com/DevSecNinja/truenas-apps/commit/a7ab32142e441da6198c093b10ef8efe28b8e823))
- **dccd**: Improve git update logic with concise logging and quiet checkout ([`ec6d4d1`](https://github.com/DevSecNinja/truenas-apps/commit/ec6d4d1dc07c5811c093245ad038ceb5f4a9a1b8))
- **plex**: Simplify media mount points by consolidating into a single directory ([`0b1b4e3`](https://github.com/DevSecNinja/truenas-apps/commit/0b1b4e3838334fa3de080c9cb0a20a9e34893669))
- **dccd**: Enhance deployment logic for bootstrap projects to run in foreground ([`357920e`](https://github.com/DevSecNinja/truenas-apps/commit/357920e3b46fb99f89c0c5e555d375a83a77702e))
- **dccd**: Adjust app name handling to remove leading underscores for TrueNAS compatibility ([`c79e546`](https://github.com/DevSecNinja/truenas-apps/commit/c79e546b42c16dab199d3f034cee0fe330eaa234))
- **immich**: Re-enable hardware acceleration for transcoding service ([`0060b9f`](https://github.com/DevSecNinja/truenas-apps/commit/0060b9f44185610762e1339b50eef88b536f2f05))
- **architecture**: Update group permissions and references for media datasets ([`137ce97`](https://github.com/DevSecNinja/truenas-apps/commit/137ce9724009f34787459545f9178b0fe5ee0d02))
- **gatus**: Update external endpoint configuration to use public DNS resolver and add certificate expiration check ([`804fb3b`](https://github.com/DevSecNinja/truenas-apps/commit/804fb3b94c4a7e1ccd43fdc8ecaa3b086bcafb61))
- **gatus**: Update DNS resolver timeout and add IP_DNS_SERVER_1 variable ([`8d30f3b`](https://github.com/DevSecNinja/truenas-apps/commit/8d30f3b5652b86250388c34138f6b29ff128402f))
- **adguard**: Add forward-tls-upstream to DDNS and V60 forward zones ([`c8084f0`](https://github.com/DevSecNinja/truenas-apps/commit/c8084f0c1897c1d183e95cd6628a7635167b4c0e))
- **devcontainer**: Remove auth sock ([`3d513a1`](https://github.com/DevSecNinja/truenas-apps/commit/3d513a1ed0615c27cc56b68fe4a8b9527b9c27e8))
- **devcontainer**: Add SSH_AUTH_SOCK to remote environment and update mounts ([`854cd0d`](https://github.com/DevSecNinja/truenas-apps/commit/854cd0d28815cc3d12fec3306985c3777cdfbd32))
- **immich**: Update Postgres volume path for new postgresql ([`1f73bc7`](https://github.com/DevSecNinja/truenas-apps/commit/1f73bc719727b8506a368227b21a6d593d8225f4))
- **adguard**: Revert & comment out Cloudflare DNS addresses in fallback and forward zones ([`156abbc`](https://github.com/DevSecNinja/truenas-apps/commit/156abbc272ae69cab263979227ae50e61e669abe))
- **adguard**: Add Cloudflare DNS addresses to forward zones configuration to improve stability ([`4167d9f`](https://github.com/DevSecNinja/truenas-apps/commit/4167d9f6a4fe72957d79fbda52f6ec6860f32604))
- **dccd**: Comment out ownership restoration logic as it's handled by init containers ([`a1e6596`](https://github.com/DevSecNinja/truenas-apps/commit/a1e65967de1e14cbf7d1ec470a76d14a2ce76865))

### Documentation

- **architecture**: Add commit message convention section with guidelines ([`a0b37db`](https://github.com/DevSecNinja/truenas-apps/commit/a0b37db2345d5f86a736dd24983c84f719fb509e))

### Features

- **renovate**: Add automerge label and update auto-merge rules for GitHub Actions ([`adf21be`](https://github.com/DevSecNinja/truenas-apps/commit/adf21be1af2ca1b0bf01dbfe5f1b10489ca6c3d1))
- **renovate**: Add package rules for dependency management and custom versioning ([`e553a24`](https://github.com/DevSecNinja/truenas-apps/commit/e553a240385622a0359080f2f77b3be5baff9451))
- **renovate**: Add new configuration files for Renovate, including autoMerge, customManagers, groups, labels, and semanticCommits ([`96150de`](https://github.com/DevSecNinja/truenas-apps/commit/96150de08d2bd809e24a5b7e488ec7a676e5f15f))
- **adguard**: Add A record for photos-noauth service ([`7040d78`](https://github.com/DevSecNinja/truenas-apps/commit/7040d7846c37b86e11db4b920e7c0c8b89e5b4da))
- **immich**: Add initial README, configuration files, and envsubst script for deployment ([`57b3259`](https://github.com/DevSecNinja/truenas-apps/commit/57b3259c533a1f3de10dfa1f487160a61f0dc864))
- **dccd**: Add GATUS_DNS_SERVER option for custom DNS in Gatus curl calls ([`e45acd4`](https://github.com/DevSecNinja/truenas-apps/commit/e45acd4f4c78d141e4abf3b50d0119891e32576e))
- **gatus**: Add custom alert configuration with webhook support ([`6f95f4e`](https://github.com/DevSecNinja/truenas-apps/commit/6f95f4eaeb938b60d93f1261b7cc35547dae454e))
- **aliases**: Add alias for viewing recent dccd cron job logs ([`3c9a261`](https://github.com/DevSecNinja/truenas-apps/commit/3c9a261a955e7a0d992bda0ba71845cd655a2e46))
- **gatus**: Enable /events stream access for gatus-sidecar in compose file ([`5aaedc5`](https://github.com/DevSecNinja/truenas-apps/commit/5aaedc5ab7ee60b5e0b5df4444a574452d230f3e))
- **radarr**: Add stable MAC address variables for Radarr service configuration ([`38c729c`](https://github.com/DevSecNinja/truenas-apps/commit/38c729c72d2c4431198a35ba12492e40a1f1a483))
- **adguard**: Update A records for services to point to SVLNAS ([`d84965e`](https://github.com/DevSecNinja/truenas-apps/commit/d84965ed126a350e7345dd23091073e4aa22d786))
- **aliases**: Update docker commands for stack management and add ddown alias ([`b9b2660`](https://github.com/DevSecNinja/truenas-apps/commit/b9b266074c93e62979d144685451fc08e2aa067a))
- **radarr**: Update VLAN IP variables for Radarr service configuration ([`f53fa2e`](https://github.com/DevSecNinja/truenas-apps/commit/f53fa2e0c74b731305deb8d5530a4a8dfc405020))
- **radarr**: Add Radarr service to documentation and configuration ([`3fb46c2`](https://github.com/DevSecNinja/truenas-apps/commit/3fb46c29006b8a9604008f89983354ec34ec814e))
- **adguard**: Add split-horizon configuration for local-domain queries ([`5df02f7`](https://github.com/DevSecNinja/truenas-apps/commit/5df02f725aa7eefe9a8c09935338f106d39eb53a))
- **adguard**: Update DNS configuration to enhance IPv6 support and streamline fallback DNS entries ([`2e4a2df`](https://github.com/DevSecNinja/truenas-apps/commit/2e4a2df0865417fc8821a016768972193324ba59))
- **radarr**: Dhcp driver not available for init container ([`4fd2ea0`](https://github.com/DevSecNinja/truenas-apps/commit/4fd2ea08b29655d3b4343f74db138526198976f0))
- **radarr**: Update radarr-init container to validate VLAN 70 egress and add DDNS_DOMAIN support ([`075bd28`](https://github.com/DevSecNinja/truenas-apps/commit/075bd285aef69b724261d786f9bc06971afc5a5b))
- **dccd**: Update log message to indicate suppressed output for one-shot deployment ([`a7b1325`](https://github.com/DevSecNinja/truenas-apps/commit/a7b1325c1551a3c604b4827e09e6f69bcc2cf5b0))
- **dccd**: Suppress output for one-shot container deployment logs ([`495bd9b`](https://github.com/DevSecNinja/truenas-apps/commit/495bd9b2ab3728907e68b8223113ea37980a8c94))
- **dccd**: Revert back to one-shot bootstrap logic from 357920e ([`05a79cc`](https://github.com/DevSecNinja/truenas-apps/commit/05a79ccaf0c8df3ceb10ccc9ae5c436c209eeb93))
- **dccd**: Enhance ownership check for root-owned files and provide manual fix instructions ([`f424aae`](https://github.com/DevSecNinja/truenas-apps/commit/f424aaed8ab87311a1ca2d799fd396fd8081bcfa))
- **radarr**: Add initial Radarr service configuration and environment secrets ([`cacaff6`](https://github.com/DevSecNinja/truenas-apps/commit/cacaff673f3b77cc0867b8a195315ee337c7ac82))
- **dccd**: Enhance redeploy function to explicitly wait for specified services ([`570df30`](https://github.com/DevSecNinja/truenas-apps/commit/570df30b4853e93fbd7f968e5e50465756d3f7c9))
- **dccd**: Update user instructions and enforce non-root execution for improved security ([`b7f0933`](https://github.com/DevSecNinja/truenas-apps/commit/b7f093345c58a0e618cc76eb8d05ed2f05eb212a))
- **aliases**: Remove sudo from ddeploy and dccd aliases for improved usability ([`020fc29`](https://github.com/DevSecNinja/truenas-apps/commit/020fc29fbc64799c0bbcf060b4674ab920c66ce3))
- **architecture**: Update dataset layout for downloads and media organization ([`7b62ed6`](https://github.com/DevSecNinja/truenas-apps/commit/7b62ed622ed38e35efe5fb85d38ed25d5da67621))
- **bootstrap**: Expand downloads directory structure for torrents and usenet ([`969e0b2`](https://github.com/DevSecNinja/truenas-apps/commit/969e0b27e853551728a3abeb70df4747f6de37b9))
- **aliases**: Add alias to show resource usage of all containers ([`faedd6d`](https://github.com/DevSecNinja/truenas-apps/commit/faedd6de74e71a7e7bcb8da3880ffb281d639382))
- **unifi**: Run guest portal on 443 ([`e8c195f`](https://github.com/DevSecNinja/truenas-apps/commit/e8c195f6558114d2c1b90f8a10ba9f74f131d7a2))
- **unifi**: Add Traefik configuration for guest portal access ([`2a02cc5`](https://github.com/DevSecNinja/truenas-apps/commit/2a02cc5799fe92039ea35cea4efc8603561100e9))
- **adguard**: Add remote control configuration for unbound ([`deaaab5`](https://github.com/DevSecNinja/truenas-apps/commit/deaaab541f581fb74ec215f52a077d216b01263e))
- **plex**: Add README for Plex service setup and configuration details ([`3caab12`](https://github.com/DevSecNinja/truenas-apps/commit/3caab128b4db628cf2bf9fbb41185c428b935e9e))
- **dccd**: Add new deployment aliases for all apps and graceful updates ([`0490dc2`](https://github.com/DevSecNinja/truenas-apps/commit/0490dc266099f48194749c2042442268ede77a7a))
- **architecture**: Update dataset structure and permissions for media and downloads ([`bb784d0`](https://github.com/DevSecNinja/truenas-apps/commit/bb784d0209a3f4e01ed469a4ac800e6b09f289fb))
- **aliases**: Add shell aliases and helper functions for Docker management ([`fe7c34d`](https://github.com/DevSecNinja/truenas-apps/commit/fe7c34d9efbd6da757e1f7ab94f2e79e22d696cd))
- **gatus**: Add DNS health checks for AdGuard and external resolution validation ([`295787b`](https://github.com/DevSecNinja/truenas-apps/commit/295787b74683e91c917cc170d8d7f63a5a24e2b5))

### Miscellaneous

- **deps**: Update docker.io/library/alpine docker tag to v3.23 ([`72adc9f`](https://github.com/DevSecNinja/truenas-apps/commit/72adc9ffc823c32e687b27e4702f0eae804fb6fd))

## [0.9.0] - 2026-04-04

### Bug Fixes

- **unbound**: Comment out unused A records for SVLPROD and SVLINFRA ([`8079b28`](https://github.com/DevSecNinja/truenas-apps/commit/8079b28405b4b4ac1068ca0ebb13b8d6647eea50))
- **unbound**: Update unifi A records to point to SVLNAS instead of SVLINFRA ([`2d93190`](https://github.com/DevSecNinja/truenas-apps/commit/2d931904f92c2b1f2fcce249b7af68d0b21a3226))
- **unifi**: Increase pids_limit to 300 to prevent thread creation errors under load ([`7513c1a`](https://github.com/DevSecNinja/truenas-apps/commit/7513c1a84a180182dabb845b00a21d3ef0c47b1a))
- **mongo-init**: Add dbOwner role for temporary restore database to ensure successful restores ([`58187c7`](https://github.com/DevSecNinja/truenas-apps/commit/58187c7475ba6e2faeb09709765ea8e0734aed5d))
- **image-security**: Update SARIF upload process to combine per-image results into a single file ([`13625f1`](https://github.com/DevSecNinja/truenas-apps/commit/13625f12b0e7a04e36e2d79ed03a5ee99d3f1125))
- **image-security**: Update script comments and ensure unique runAutomationDetails.id for SARIF uploads ([`6c19b53`](https://github.com/DevSecNinja/truenas-apps/commit/6c19b53d3d62678c33a59ec939365db3c83f2b69))
- **renovate**: Update minimum release age for various managers and datasources to 14 days ([`4644903`](https://github.com/DevSecNinja/truenas-apps/commit/464490362739799b251ce7887fc7787efbe81216))
- **image-security**: Ensure image age check job runs only on non-pull request events ([`a26c2f0`](https://github.com/DevSecNinja/truenas-apps/commit/a26c2f07d62e9d76b3e539c0af5ec4ab80742342))
- **envsubst**: Handle unresolved placeholders gracefully in envsubst scripts ([`1d8ddf3`](https://github.com/DevSecNinja/truenas-apps/commit/1d8ddf3557a60603cd8b1131b3fb1e517a2007b3))
- **envsubst**: Update comments to clarify placeholder format in scripts ([`d9655fc`](https://github.com/DevSecNinja/truenas-apps/commit/d9655fcc0ddb102ab7303ff7ed0ec92501b5179c))
- **envsubst**: Improve unresolved placeholder detection by including line numbers ([`f3ea267`](https://github.com/DevSecNinja/truenas-apps/commit/f3ea267fdb8afe233cbd9b11f60be40d9bccd02e))
- **homepage**: Adjust tmpfs configuration to prevent EROFS warning and ensure app stability ([`188acea`](https://github.com/DevSecNinja/truenas-apps/commit/188aceada2abaf0b725a0142d61d7cbdbecec9b7))
- **adguard**: Remove HaGeZi's DynDNS Blocklist from filters section in AdGuardHome configuration ([`7fa4313`](https://github.com/DevSecNinja/truenas-apps/commit/7fa4313540d4dab6cb6f512899be29f93cb95320))
- **adguard**: Remove HaGeZi's DNS Rebind Protection filter and adjust IDs for consistency ([`2a5e801`](https://github.com/DevSecNinja/truenas-apps/commit/2a5e80125693fcea22d9236eceb64d4c843c381c))
- **adguard,dccd**: Enhance ownership commands in scripts and compose files with verbose output for better debugging ([`cfd8e8d`](https://github.com/DevSecNinja/truenas-apps/commit/cfd8e8d41eb2eddc3faee75ee61157db321f8a80))
- **adguard**: Update AdGuard configuration and scripts for improved functionality and security ([`412b529`](https://github.com/DevSecNinja/truenas-apps/commit/412b529edfc061082126f176e4db5f4a6dcaada3))
- **dozzle,immich**: Update socket-proxy and postgres images to latest versions in compose files ([`c690eb2`](https://github.com/DevSecNinja/truenas-apps/commit/c690eb2f18bea26df726225baedd98de5cd80b8e))
- **image-security**: Enhance image age check script to determine last pushed timestamp from Docker Hub and improve handling of OCI config timestamps ([`236764b`](https://github.com/DevSecNinja/truenas-apps/commit/236764b273d13a8b8c4e3996a36414a34b156b53))
- **image-security**: Remove unnecessary exit statement from stale image detection script ([`21fcfc4`](https://github.com/DevSecNinja/truenas-apps/commit/21fcfc4ab0465a8c666d7eed46d7e5058646a6b1))
- **image-security**: Enhance Trivy image scan script to validate SARIF output and improve error handling ([`834a693`](https://github.com/DevSecNinja/truenas-apps/commit/834a6935384c98b0be9b4d2f914ca9206516f49d))
- **image-security**: Enhance stale image detection script to improve issue creation and message clarity ([`ce74dd7`](https://github.com/DevSecNinja/truenas-apps/commit/ce74dd7758774285dc7657a5455902c4966d27b2))
- **image-security**: Improve error handling in image age check and enhance SARIF merging in vulnerability scan ([`b833130`](https://github.com/DevSecNinja/truenas-apps/commit/b833130083c97ec1a11b53d2e4eb8b1a09d55156))
- **adguard**: Uncomment logging configuration in forward-records.conf for visibility in docker logs ([`5a1ad92`](https://github.com/DevSecNinja/truenas-apps/commit/5a1ad92b74f02789d8f9054d3a5cd8642771f0a4))
- **adguard**: Network configuration: change adguard-unbound to use adguard-frontend and remove adguard-backend ([`ebab7e1`](https://github.com/DevSecNinja/truenas-apps/commit/ebab7e1900ca8f0e2f4d59c41ebcdf98d73e57fc))
- **adguard**: Refactor logging configuration: comment out logging settings in forward-records.conf ([`7310c75`](https://github.com/DevSecNinja/truenas-apps/commit/7310c75d0ca43780fa283653be0dcb10bafa299b))
- **adguard**: Enhance healthcheck command: ensure successful DNS resolution by checking for NOERROR response ([`41d6582`](https://github.com/DevSecNinja/truenas-apps/commit/41d658263f28c1b0ff6869bc18fe3f9581bc519a))
- **adguard,dccd**: Enhance log_message function in dccd.sh with colorized output for better visibility; remove unnecessary newline in AdGuardHome.yaml ([`3e9bcea`](https://github.com/DevSecNinja/truenas-apps/commit/3e9bcea8a94d4c19b9d9c2db019709a2beff8365))
- **adguard**: Update AdGuardHome configuration: disable IPv6 for now & update to latest schema v33 ([`d5b0dca`](https://github.com/DevSecNinja/truenas-apps/commit/d5b0dca47c784762b6776ccc309cb6c96201528d))
- **gatus,traefik-forward-auth**: Remove commented-out HTTP endpoint configurations and update DNS query name in Gatus config; add Gatus health check URL in Traefik Forward Auth compose file ([`7fdaa39`](https://github.com/DevSecNinja/truenas-apps/commit/7fdaa39373f4f10ce0bd75a92d9d47c168493e9b))
- **metube**: Update download path for metube service to use archive pool ([`debc193`](https://github.com/DevSecNinja/truenas-apps/commit/debc193eb2a58eaa977a74c6ddb40d315c6b51d0))
- **plex**: Update PLEX_CLAIM_TOKEN ([`5d84ef9`](https://github.com/DevSecNinja/truenas-apps/commit/5d84ef9791c39932dca2ce4e5839a79b3aa873c0))
- **architecture,immich**: Update architecture and compose documentation for private data groups ([`97d0d95`](https://github.com/DevSecNinja/truenas-apps/commit/97d0d95e0278c2d9ea41fedc627280b921451783))
- **plex**: Remove exposed port mapping for plex service after initial setup ([`198f207`](https://github.com/DevSecNinja/truenas-apps/commit/198f207b8dfae5858e483bd5d0fe0977cdb9610c))
- **plex**: Update PLEX_CLAIM_TOKEN and metadata in secret.sops.env for consistency ([`7ac899c`](https://github.com/DevSecNinja/truenas-apps/commit/7ac899cfedf13d7e1b716fc61780bbf394114e81))
- **plex**: Ownership command for plex-init service to match media-readers GID ([`2988315`](https://github.com/DevSecNinja/truenas-apps/commit/2988315858f9a7aaddd6f771d8b04340b11a8db2))
- **traefik**: Ownership and permissions setup for acme directory in traefik-init service ([`773c9c6`](https://github.com/DevSecNinja/truenas-apps/commit/773c9c6f91061c41e1a4de2ac0787773a391fa2e))
- **adguard**: Enhance adguard-init service to seed AdGuardHome.yaml on fresh installs and ensure proper ownership of directories ([`7a09a60`](https://github.com/DevSecNinja/truenas-apps/commit/7a09a60367d1090bc567b263b63f3e4baf6fa36f))
- **compose**: Update image references to include docker.io prefix and add healthchecks ([`5b9284f`](https://github.com/DevSecNinja/truenas-apps/commit/5b9284fe3804a1fb0ef41bb1c45ec65765e99b0b))
- **dccd,immich**: Enhance dccd.sh to ignore file permission changes and update compose.yaml to set read-only and tmpfs options for improved security ([`76a3042`](https://github.com/DevSecNinja/truenas-apps/commit/76a3042bf71e0ad0ec91cfdf8227dc7ff1ae8556))
- **immich**: Comment out hardware acceleration configuration in compose file for future re-enablement ([`b04fe53`](https://github.com/DevSecNinja/truenas-apps/commit/b04fe53113e9654d5e617800133855baa3ef0a60))

### CI/CD

- **github**: Add bug and enhancement labels to GitHub labels configuration ([`f451533`](https://github.com/DevSecNinja/truenas-apps/commit/f451533370a59dec87617ca84a05a9ed3eac7cc3))
- Add GitHub workflows for label synchronization and image security checks ([`7d52190`](https://github.com/DevSecNinja/truenas-apps/commit/7d521907c9dfc619f874c0b0f66701775de939b4))
- **image-security**: Add GitHub Actions for stale image detection and vulnerability scanning ([`05de2f3`](https://github.com/DevSecNinja/truenas-apps/commit/05de2f3ad57c5b342b0d767264f43906f987ba06))

### Documentation

- **config.yaml**: Clarify envsubst placeholder format in comments ([`5e125a1`](https://github.com/DevSecNinja/truenas-apps/commit/5e125a1b998989602decbf7ba4874259ffbb1ad2))
- **github**: Add Copilot instructions for repository setup and validation ([`f22079a`](https://github.com/DevSecNinja/truenas-apps/commit/f22079ad3539e3e64b0e3ae9bd12da4317e4c4b0))
- **architecture**: Update architecture documentation to improve clarity on init container usage and volume ownership ([`261de11`](https://github.com/DevSecNinja/truenas-apps/commit/261de113898600d4be407faed288fbd587894664))
- **architecture**: Clarify requirements for init containers regarding DAC_OVERRIDE and bind-mount paths in architecture documentation ([`aea7315`](https://github.com/DevSecNinja/truenas-apps/commit/aea73150e0650a3bac42ff5695378023c21dd311))
- **architecture**: Update documentation for dataset permissions and cloning process ([`d9fd27b`](https://github.com/DevSecNinja/truenas-apps/commit/d9fd27b397fae8e4b248840b3b113a0160cda9a7))
- **disaster-recovery**: Update disaster recovery instructions for repository cloning process ([`9733a5f`](https://github.com/DevSecNinja/truenas-apps/commit/9733a5f2d5313bdfe2128b048e119f0de135d327))
- **architecture,disaster-recovery**: Add disaster recovery documentation for TrueNAS app stack restoration ([`9bcc3fd`](https://github.com/DevSecNinja/truenas-apps/commit/9bcc3fd856f30c93e41fec06081164a91ee46c66))
- **architecture**: Fix formatting of NFSv4 ACL entries in architecture documentation ([`11673fa`](https://github.com/DevSecNinja/truenas-apps/commit/11673fa7d218ebe123688139b148d3d7939f574a))
- **architecture**: Update architecture documentation for Apps dataset ACLs and permissions ([`2395f6d`](https://github.com/DevSecNinja/truenas-apps/commit/2395f6dcaf5812eab485b1321c40eeeea43e77d4))

### Features

- **homepage,traefik-forward-auth**: Add tmpfs mount for Next.js server pages and enhance placeholder verification in envsubst script ([`d8aa416`](https://github.com/DevSecNinja/truenas-apps/commit/d8aa416fa3c0e17c1c87c81011eaae24ad846cff))
- **dozzle**: Add init container for data ownership setup ([`1c2b30b`](https://github.com/DevSecNinja/truenas-apps/commit/1c2b30bd8066f5012aca18d720b49cd4c86b81ff))
- **adguard**: Add CA certificates bundle to unbound configuration for upstream DoT verification ([`8749895`](https://github.com/DevSecNinja/truenas-apps/commit/87498953a39699960776b1da57ac78203f309112))
- **renovate**: Add custom versioning for linuxserver images in Renovate configuration ([`021913d`](https://github.com/DevSecNinja/truenas-apps/commit/021913d4177757f018808b5da82bb6d6274e6064))
- **adguard**: Add logfile, verbosity, and log-servfail settings to forward-records.conf ([`680f334`](https://github.com/DevSecNinja/truenas-apps/commit/680f334c5ad6fd981c6a22d72be45b10a69cfc89))
- **adguard**: Add external domain resolution to unbound healthcheck ([`dc650cd`](https://github.com/DevSecNinja/truenas-apps/commit/dc650cdbe7a559bb32e3bd1fd5f9e0114f8da713))
- **adguard**: Add security and ad-blocking filter lists to AdGuardHome configuration ([`a52e1bb`](https://github.com/DevSecNinja/truenas-apps/commit/a52e1bb51714c9c8bfedd988ea5dcab5f1ccd021))
- **adguard,dozzle**: Add subdomain entry for logs service and enable system info in Dozzle ([`85e105b`](https://github.com/DevSecNinja/truenas-apps/commit/85e105b1a132a875fb33ab1bbe0c304a76d5fffa))
- **dozzle,traefik**: Add Dozzle service and update architecture documentation ([`726f1b8`](https://github.com/DevSecNinja/truenas-apps/commit/726f1b866fd9ed5e8f5b82a6d4a6332ddc606a8d))
- **immich**: Add /run tmpfs mount for gunicorn socket in immich server ([`5819058`](https://github.com/DevSecNinja/truenas-apps/commit/5819058f0c4d60c9648e353199117ba28c2e2adc))
- **immich**: Add DAC_OVERRIDE capability for immich-server to enable recursive chown on /upload ([`e62c3e6`](https://github.com/DevSecNinja/truenas-apps/commit/e62c3e6bf8b689cc4b058531188236affb6fb06f))
- **gatus**: Add TODO note for healthcheck support in gatus service ([`fab8ea9`](https://github.com/DevSecNinja/truenas-apps/commit/fab8ea924573804042c11c31721bfd6f411fa200))
- **renovate**: Add minimum release age for various managers and datasources in renovate configuration ([`c4db6e5`](https://github.com/DevSecNinja/truenas-apps/commit/c4db6e539b4323ef02944281fd94485a72afa5b1))
- **plex**: Add KILL capability for temporary Plex process during server claiming ([`d2342f3`](https://github.com/DevSecNinja/truenas-apps/commit/d2342f3b26485a27243f0654b20e76ddf1c3cea2))
- **plex**: Add plex-init service to set ownership of plex-data volume on fresh installs ([`24a19aa`](https://github.com/DevSecNinja/truenas-apps/commit/24a19aae90ba52f94f68d63a2c553cd257f3af81))
- **gatus**: Add gatus-init service to manage config ownership and permissions ([`c2c9772`](https://github.com/DevSecNinja/truenas-apps/commit/c2c9772013867d9e624b2ad808cb60c229595584))

### Miscellaneous

- **deps**: Update ghcr.io/immich-app/postgres docker tag to v18 ([`baf7a25`](https://github.com/DevSecNinja/truenas-apps/commit/baf7a252caa754a6ed693e71b1a5b14d81e15347))
- **deps**: Update lscr.io/linuxserver/unifi-network-application docker tag to version-10.1.89 ([`59a632e`](https://github.com/DevSecNinja/truenas-apps/commit/59a632e23e10f3930258c0eae13db440715fbe67))
- **adguard**: Improve healthcheck for adguard-unbound service and add verification for unresolved placeholders in envsubst script ([`8fbee78`](https://github.com/DevSecNinja/truenas-apps/commit/8fbee7878cb4e9ba5e9ae05419575f0c1f463e43))
- **adguard**: Add validation comment for adguard-unbound configuration in compose.yaml ([`f29939d`](https://github.com/DevSecNinja/truenas-apps/commit/f29939d9d67a88399bab67827769a8fdde900d33))
- **deps**: Update dependency jdx/mise to v2026.4.3 ([`b0ba2f3`](https://github.com/DevSecNinja/truenas-apps/commit/b0ba2f3ce591a996f79fb756de0a4ca9fdeec7af))
- **adguard**: Let Unbound do the caching ([`a189e98`](https://github.com/DevSecNinja/truenas-apps/commit/a189e98e2d700c4364277543797e6325fe59b906))
- **plex**: Refine ownership setup for plex-init service to ensure proper permissions on fresh installs ([`1ad03df`](https://github.com/DevSecNinja/truenas-apps/commit/1ad03dff695a68695d37d36baa70f0c535cfa7aa))
- **immich**: Temporarily disable read-only and tmpfs options for immich-server due to compatibility issues ([`24ab05a`](https://github.com/DevSecNinja/truenas-apps/commit/24ab05acbb552816936e84b928f644977fa1b4c4))
- **deps**: Update docker.io/valkey/valkey:9-alpine Docker digest to e1095c6 ([`9cf634f`](https://github.com/DevSecNinja/truenas-apps/commit/9cf634fc4ae179a4fc88cad232851d059aff8370))

### Refactoring

- Rename src/ to services/ ([`ae4cd0c`](https://github.com/DevSecNinja/truenas-apps/commit/ae4cd0cf61f39bf9c824bed9f3b06d2025c16381))
- **adguard**: Healthcheck for adguard-unbound service to use inline command for better compatibility and reduce dependency on external scripts ([`824dd00`](https://github.com/DevSecNinja/truenas-apps/commit/824dd0009ee0bba33d8a673b4c3ec71e29ae0ee9))
- **adguard**: AdGuard service configuration to enhance security and privilege management ([`0b46d8b`](https://github.com/DevSecNinja/truenas-apps/commit/0b46d8b6c066e2dd6aa60942427d6dcde6b896a4))
- **ci,image-security**: SARIF upload process to handle per-image files and improve empty SARIF generation ([`1b77fe6`](https://github.com/DevSecNinja/truenas-apps/commit/1b77fe6ce32487c076e8128de1b09b13511ebe89))
- **image-security**: SARIF merging logic to improve handling of multiple runs and deduplicate rules ([`14159bd`](https://github.com/DevSecNinja/truenas-apps/commit/14159bdffac8c85f1c35edb72acc1c45e4c9731a))
- **adguard**: Update adguard-unbound-init ownership and command execution ([`a55de41`](https://github.com/DevSecNinja/truenas-apps/commit/a55de4156f5cc065a74abb30b46230921be216d5))
- **adguard**: Remove redundant WPAD local-zone entry from forward-records.conf ([`f1ed4f8`](https://github.com/DevSecNinja/truenas-apps/commit/f1ed4f88782d1df5f50ae8377a73f3b41d0ccbd1))
- **adguard**: AdGuard configuration: update rate limits, adjust upstream timeout, enable log compression, and modify DNS forwarding settings ([`c38f1aa`](https://github.com/DevSecNinja/truenas-apps/commit/c38f1aa059afa72fb73c9a6e8ecf7c744ab60dc7))
- **adguard,gatus**: Volume mounts in compose files to use bind mounts for data directories ([`8a13870`](https://github.com/DevSecNinja/truenas-apps/commit/8a138706810f40be93f7ca3443b5f97ed9818380))
- **dccd**: Migrating to encrypted apps folder and therefore updating dataset references from 'Apps' to 'apps' ([`8b6b28f`](https://github.com/DevSecNinja/truenas-apps/commit/8b6b28f1405d37b11c688abcee90fe0fa9f750c7))
- Implement new PUID/GUID across services ([`8cbe2c4`](https://github.com/DevSecNinja/truenas-apps/commit/8cbe2c4fda6d49d5770dae86e0b4b6471d31c0e7))

## [0.8.0] - 2026-04-02

### Bug Fixes

- **traefik**: Update Immich middleware chains to use loose rate limiting for improved performance ([`f0857f5`](https://github.com/DevSecNinja/truenas-apps/commit/f0857f556b619b321d179d4a1a0a401abb72932a))
- **homepage**: Reorder commands in homepage-init to ensure permissions are set before ownership ([`2fc3257`](https://github.com/DevSecNinja/truenas-apps/commit/2fc32574b1bc7fbe94b4b8ec564afb6e8c2692dc))
- **homepage**: Update homepage-init command to set directory and file permissions for /config ([`b1ae568`](https://github.com/DevSecNinja/truenas-apps/commit/b1ae568ffbe6b557edfb4f67e33a7cbaf2d2d8eb))
- **immich**: Update healthcheck command for Redis service to use valkey-cli ([`32cf9df`](https://github.com/DevSecNinja/truenas-apps/commit/32cf9df3ed924a1fdf3b3fe0096646111c5e8ca1))
- **dccd**: Update Gatus CD key format to match external-endpoint definition in config ([`ef44083`](https://github.com/DevSecNinja/truenas-apps/commit/ef44083f41d2cd1e4af38becc5ba989b9eae03ca))
- **dccd**: Enhance Gatus CD token sourcing from .env file and update usage instructions ([`6c7f75e`](https://github.com/DevSecNinja/truenas-apps/commit/6c7f75e058e3f04ec4684e3ad0ba3806373e599d))
- **homepage**: Update PGID for homepage ([`69fed9a`](https://github.com/DevSecNinja/truenas-apps/commit/69fed9abcccc1d73a04c6088681d45da9f4d8c0a))
- **vscode**: Update age key file path in VSCode settings ([`5956793`](https://github.com/DevSecNinja/truenas-apps/commit/595679376b508946a6de2cae7386e1dc2ec7b405))
- **gatus**: Disable automatic monitoring in Gatus ([`098c9cb`](https://github.com/DevSecNinja/truenas-apps/commit/098c9cbd74ed3c8033272b5dd900c5cfdf7a4026))
- **mise**: Duplicate entry for checkov in mise.toml ([`f138dc4`](https://github.com/DevSecNinja/truenas-apps/commit/f138dc4b70d0b65bc521a1192ae7f9898d25f839))
- **mise**: Update mise.lock to add provenance for actionlint, lefthook, and zizmor tools ([`92f1651`](https://github.com/DevSecNinja/truenas-apps/commit/92f165198bc86feef3f726156223f2aa847c2f49))
- **devcontainer**: Update devcontainer configuration to include dprint path and maintain consistency ([`158b2f6`](https://github.com/DevSecNinja/truenas-apps/commit/158b2f6e2dbdfd416e4cf765fcc4bec0ea5f1501))

### Documentation

- **github**: Add prompt for creating new Docker Compose apps in TrueNAS repository ([`d97e0bc`](https://github.com/DevSecNinja/truenas-apps/commit/d97e0bca0c64b90aa8329b62d49659cb6e0ed6d3))

### Features

- **traefik**: Add Immich-specific middleware chains and secure headers for enhanced security ([`4b6b6bd`](https://github.com/DevSecNinja/truenas-apps/commit/4b6b6bdb2686fa58b14e9eb747829459cc68d6c9))
- **homepage**: Add FOWNER capability to homepage service for file permission management ([`278615f`](https://github.com/DevSecNinja/truenas-apps/commit/278615fe230f5cb1a9eacce17ee3592ae09a9da1))
- **dccd**: Add error tracking for deployment failures in dccd.sh ([`b076e30`](https://github.com/DevSecNinja/truenas-apps/commit/b076e30d072517d3a1607cc7df23d9869cf6037e))
- **immich**: Add SETUID and SETGID capabilities for Valkey's entrypoint in Redis service ([`7de9308`](https://github.com/DevSecNinja/truenas-apps/commit/7de9308479067fb59e93dcab755140909a2cbc9a))
- **immich**: Add capability to chown /data for Valkey's entrypoint in Redis service ([`6ee407b`](https://github.com/DevSecNinja/truenas-apps/commit/6ee407b8a46cf80d80caa55f154084042d753aac))
- **dccd**: Add support for sourcing Gatus CD token from .env file if not set ([`2f804d9`](https://github.com/DevSecNinja/truenas-apps/commit/2f804d92a8a2aa13f842fcbd8709256c1db5d4f1))
- **immich,shared**: Add Immich service configuration and environment setup for TrueNAS ([`d6c7669`](https://github.com/DevSecNinja/truenas-apps/commit/d6c766921b482c47197b1a91d1a9f538f272409f))
- **adguard**: Add A records for adguard, apps, status, and traefik services ([`9194e97`](https://github.com/DevSecNinja/truenas-apps/commit/9194e970a09d1bc7e077592c7692f6de5490e79f))
- **renovate**: Add rule to flag stale dependencies over 1 year old ([`f82c8d1`](https://github.com/DevSecNinja/truenas-apps/commit/f82c8d14ea0ddc1ddc333d94574856198747c258))
- **dccd,gatus**: Add Gatus external endpoint webhook for cd status ([`bf3ca3a`](https://github.com/DevSecNinja/truenas-apps/commit/bf3ca3ac7ceff4260051900767306172e10e60c4))
- **gatus**: Add Gatus endpoints to default Docker group ([`df5b808`](https://github.com/DevSecNinja/truenas-apps/commit/df5b808e58a258c2ad6ccc4c347edaeb2c0deae1))
- **dccd**: Add --build option to redeploy and update compose commands ([`beedd7d`](https://github.com/DevSecNinja/truenas-apps/commit/beedd7d7ae2eb368dc1f41be7c8899a28b4058a0))
- **gatus**: Add GATUS_CONFIG_PATH environment variable to gatus service ([`cfa31bf`](https://github.com/DevSecNinja/truenas-apps/commit/cfa31bf0b2bf3937ecd080e348b3c89be3022b22))
- **gatus**: Add gatus-sidecar and gatus-docker-proxy services to compose.yaml ([`996d243`](https://github.com/DevSecNinja/truenas-apps/commit/996d243493f2cf0ee80f3f34aa5615d529cd9683))
- **devcontainer**: Add devcontainer configuration for development environment ([`2fcbe9e`](https://github.com/DevSecNinja/truenas-apps/commit/2fcbe9ea459aebe281a806607290c9f3a448b46b))
- **vscode**: Add MCP configuration for GitHub server in VSCode ([`2f35e0e`](https://github.com/DevSecNinja/truenas-apps/commit/2f35e0ea199136a54dd9ad0d38104d0ec1ba2ae0))

### Miscellaneous

- **devcontainer**: Add git.postCommitCommand setting to disable post-commit hooks ([`5c32d2f`](https://github.com/DevSecNinja/truenas-apps/commit/5c32d2fcd25b55ee2235c0b0efa8e3835feb49e8))
- **deps**: Update ghcr.io/immich-app/postgres Docker tag to v16 ([`999754b`](https://github.com/DevSecNinja/truenas-apps/commit/999754b39f6c0f4e6dacce755cb984e7735c2e6d))
- **deps**: Update immich monorepo to v2.6.3 ([`4a08415`](https://github.com/DevSecNinja/truenas-apps/commit/4a084152a98198b19b73fb50694b7c7e1376a402))
- **vscode**: Change default terminal profile to fish in VSCode settings ([`dbb51f5`](https://github.com/DevSecNinja/truenas-apps/commit/dbb51f51fde38c0c02f0dc292834b985dd12e3a1))
- **mise**: Add provenance information for actionlint and lefthook platforms ([`47b99dc`](https://github.com/DevSecNinja/truenas-apps/commit/47b99dc10e58f2e29f7aab607464befa0ad949a3))
- **deps**: Update ghcr.io/alexta69/metube:latest Docker digest to db96c7d ([`2ffc76d`](https://github.com/DevSecNinja/truenas-apps/commit/2ffc76d1b2e87787ff428dbb6864294d4b2291a8))
- **deps**: Update dependency dprint to v0.53.2 ([`fae2e02`](https://github.com/DevSecNinja/truenas-apps/commit/fae2e029c71ca4f1e2aa83731eb63005de410660))
- **deps**: Update ghcr.io/gethomepage/homepage Docker tag to v1.12.3 ([`ddb5bc5`](https://github.com/DevSecNinja/truenas-apps/commit/ddb5bc57fbf0150405e8c4a10bdbd5d6e5c89484))
- **deps**: Update dependency jdx/mise to v2026.4.1 ([`77e0aed`](https://github.com/DevSecNinja/truenas-apps/commit/77e0aed908a9493cc68688429271e3275ce055b6))
- **ci**: Only use dotenv-linter when on x86 ([`9399207`](https://github.com/DevSecNinja/truenas-apps/commit/9399207ecfa17a83ebe05d827033c4ac6c9f25bc))
- **deps**: Pin mcr.microsoft.com/devcontainers/base Docker tag to 23fa69f ([`844d222`](https://github.com/DevSecNinja/truenas-apps/commit/844d22262ace255a84b0d1e1c8b8ceb26f27cc0d))
- **deps**: Update docker.io/library/mongo:8.2.6 Docker digest to eea8506 ([`b3e5bbc`](https://github.com/DevSecNinja/truenas-apps/commit/b3e5bbc4112050f6de6925034a80d51cd670f0fc))
- **deps**: Update ghcr.io/gethomepage/homepage Docker tag to v1.12.2 ([`0b44f23`](https://github.com/DevSecNinja/truenas-apps/commit/0b44f2339fca4d4a930b91d817fa532bac53cf8f))
- **deps**: Update dependency pipx to v1.11.1 ([`632612e`](https://github.com/DevSecNinja/truenas-apps/commit/632612eea7fc0bc15e9b24016003a8680f25d98d))
- **deps**: Update dependency jdx/mise to v2026.3.18 ([`b976a61`](https://github.com/DevSecNinja/truenas-apps/commit/b976a61b06467f0c22caedb718674ead9dc476f9))

### Refactoring

- **devcontainer,immich**: VSCode settings and environment files for Immich service ([`deb6645`](https://github.com/DevSecNinja/truenas-apps/commit/deb6645c66f05e4c4078cdf90709ff3179ef9932))

## [0.7.0] - 2026-03-31

### Bug Fixes

- **compose**: Add docker.io prefix to image references in compose files ([`2143caf`](https://github.com/DevSecNinja/truenas-apps/commit/2143caf0bc3bfa3c79707cdf123efe841e476cc5))
- **adguard,homepage**: Enhance ownership commands in compose files to use verbose flags for better logging ([`7bd1100`](https://github.com/DevSecNinja/truenas-apps/commit/7bd11005a8ddc1423cab3b7e98c49a9ed146e8d8))
- **homepage,traefik**: Set docker-config-readers PGID ([`7687ced`](https://github.com/DevSecNinja/truenas-apps/commit/7687ced47d188c61a750b92d51c6e1f9bb8cd3c6))
- **metube**: Leverage built-in healthcheck ([`aefdd98`](https://github.com/DevSecNinja/truenas-apps/commit/aefdd98d84b657d59330f66e70b1c91c9a89fff5))
- **architecture,traefik-forward-auth**: Enhance traefik-forward-auth init container to include chown command for data directory and adjust capabilities for proper ownership management ([`10829fe`](https://github.com/DevSecNinja/truenas-apps/commit/10829fe25ba089f355111cee9768fd8c4ffcabbd))
- **traefik**: Update traefik initialization to set ownership on config directory ([`13d44ef`](https://github.com/DevSecNinja/truenas-apps/commit/13d44efb854b629de12cf399965fb49c95c319b6))
- **dccd**: Update sops file decryption to exclude 'config' directory in search ([`462ae98`](https://github.com/DevSecNinja/truenas-apps/commit/462ae984a61ed669a7bc1cb639d6b6b0e3e11f36))
- **metube**: Enhance MeTube initialization by setting ownership on metube-state volume and pre-creating download subdirectories for first boot. Update environment variable handling for GID and adjust commands for proper directory setup ([`c11b68f`](https://github.com/DevSecNinja/truenas-apps/commit/c11b68f19e367af0f4b962a6fcc5ecc244136292))
- **plex**: Update Plex service configuration comments for clarity on UID ownership and environment variable settings ([`00da50d`](https://github.com/DevSecNinja/truenas-apps/commit/00da50d6b9b45b7a37f379bf3e902256fb67b859))
- **plex**: Update Plex service configuration to enable read-only operation and adjust tmpfs settings for improved security and functionality ([`100a04a`](https://github.com/DevSecNinja/truenas-apps/commit/100a04ab1e2aae280874b7425aae2f97a4339952))
- **plex**: Update Plex setup instructions and expose port 32400 for initial configuration ([`a981fb3`](https://github.com/DevSecNinja/truenas-apps/commit/a981fb3d4be62634a0f51a9f8cde5326b6a6015a))
- **vscode**: Remove dprint extension from VSCode recommendations ([`67cc6ce`](https://github.com/DevSecNinja/truenas-apps/commit/67cc6ce796518d4893a11b4dd5e30f587b97ec8e))
- **plex**: Update PLEX_CLAIM_TOKEN and metadata in secret.sops.env ([`5b6959c`](https://github.com/DevSecNinja/truenas-apps/commit/5b6959ce85b779a44d9ceca480328a7f96138d62))
- **plex**: Increase pids_limit for Plex service to accommodate more threads for plugins, DB, and transcoding ([`ed40956`](https://github.com/DevSecNinja/truenas-apps/commit/ed409563ff0b2f79e6c46038f48fc959b5388737))
- **renovate**: Workaround for Renovate bug (renovatebot/renovate#24942) where custom regex manager cannot perform initial digest pin ([`495bc0c`](https://github.com/DevSecNinja/truenas-apps/commit/495bc0c069117e00922a4916fe7a996e5b3606bc))
- **gatus,unifi**: Update backup image references from tiredofit to nfrastack in compose files ([`0bf6734`](https://github.com/DevSecNinja/truenas-apps/commit/0bf6734f7b9710a162c9678850f62de730cb0482))
- **gatus,unifi**: Enable one-shot backup on docker compose up ([`c66eaab`](https://github.com/DevSecNinja/truenas-apps/commit/c66eaabc9cfa2c638cf2f6f695a967732d9679cc))
- **gatus**: PostgreSQL volume path and remove unnecessary PGDATA environment variable ([`d7b6b43`](https://github.com/DevSecNinja/truenas-apps/commit/d7b6b43e93d5025999bbafdd0a04dea8414b5c82))
- **dccd,gatus**: Increase WAIT_TIMEOUT to 120 seconds and extend start_period to 30 seconds for service health checks ([`d983da9`](https://github.com/DevSecNinja/truenas-apps/commit/d983da9e19d1c91eaf4363874172f176eea8184d))
- **dprint**: Formatting in markdownlint configuration file ([`47b8b3b`](https://github.com/DevSecNinja/truenas-apps/commit/47b8b3b9492255192f5d7c576c5ebc8bbfa9a76f))

### Documentation

- **architecture**: Add explicit registry prefix requirement for images in architecture documentation ([`0a809ac`](https://github.com/DevSecNinja/truenas-apps/commit/0a809ac3f99426975fdea314e69e2d823bdbc1c2))
- **architecture**: Fix table ([`4eff5be`](https://github.com/DevSecNinja/truenas-apps/commit/4eff5be60834475c0588f70a5ba1d108bb6e1dbd))
- **architecture,plex**: Clarify s6-overlay exceptions for writable root filesystem and capabilities ([`e6881b3`](https://github.com/DevSecNinja/truenas-apps/commit/e6881b3cf94a948316c4ea82da7ecb698f5d4f3a))
- **architecture**: Document pitfalls of using s6-overlay images regarding read-only and group settings ([`6c9506a`](https://github.com/DevSecNinja/truenas-apps/commit/6c9506a103a2c21cbf2266d26e6b987d76f149b4))
- **architecture**: Refactor environment variable documentation for improved clarity and consistency ([`cee508b`](https://github.com/DevSecNinja/truenas-apps/commit/cee508b06b3c3f68aae17f12f0e3551e13edf5e2))
- **database**: Add documentation for PostgreSQL major version upgrades and migration steps ([`f897225`](https://github.com/DevSecNinja/truenas-apps/commit/f89722504b452f565c08c27cbf16166cf34b1c31))

### Features

- **metube,traefik**: Add MeTube service configuration and update architecture documentation ([`dacde78`](https://github.com/DevSecNinja/truenas-apps/commit/dacde785bf068b44657d7caeae36a93e61c601ec))
- Add actionlint platform configurations for various architectures ([`e4a6bfb`](https://github.com/DevSecNinja/truenas-apps/commit/e4a6bfbca4dd2202e91f257f9a381f995ea7a771))
- **plex**: Add Traefik load balancer configuration for Plex service ([`577beda`](https://github.com/DevSecNinja/truenas-apps/commit/577bedab77e646a7dc727a740f313cfbc598da3b))
- **dccd**: Add APP_FILTER and NO_PULL options to dccd.sh for selective deployment and image pull control ([`65b5e97`](https://github.com/DevSecNinja/truenas-apps/commit/65b5e97383c6e520d3f2254b8076037723c47572))
- **plex,traefik**: Add Plex-specific middleware chain with relaxed CSP for web app access ([`35a507b`](https://github.com/DevSecNinja/truenas-apps/commit/35a507bab460ce491ff54a07363174ea46f4c040))
- **plex,traefik**: Add Plex service configuration and update architecture documentation ([`2233451`](https://github.com/DevSecNinja/truenas-apps/commit/2233451dc2f48916f5f85281965a2b89bad314c5))
- **renovate**: Add package rule to disable digest pinning for 'mise' manager ([`f3f17c1`](https://github.com/DevSecNinja/truenas-apps/commit/f3f17c12bab5901a3c0d9e84db27954e3c0fafe1))
- **gatus,unifi**: Add backup command to gatus and unifi services in compose files ([`40dc8e7`](https://github.com/DevSecNinja/truenas-apps/commit/40dc8e7cbff603e83fc2b8ef0172177e7a83d6a6))
- **dprint**: Add markdownlint configuration file with default rules ([`b7c0f6b`](https://github.com/DevSecNinja/truenas-apps/commit/b7c0f6b7db2a228ea7bb1a5f583dc4e954007ade))
- **dprint**: Implement dprint linter ([`8577d7e`](https://github.com/DevSecNinja/truenas-apps/commit/8577d7e0bdb68bc357c4abea1f16386c8b060fb8))

### Miscellaneous

- **dccd**: Get all containers - not only running ([`357121e`](https://github.com/DevSecNinja/truenas-apps/commit/357121e1f49fbc892c916e854d29e4975f701273))
- **deps**: Update dependency actionlint to v1.7.12 ([`8c110ca`](https://github.com/DevSecNinja/truenas-apps/commit/8c110ca3f5afe816f370485962853c7aa0a71597))
- **deps**: Update lscr.io/linuxserver/plex:version-1.43.0.10492-121068a07 Docker digest to cbd631f ([`113f571`](https://github.com/DevSecNinja/truenas-apps/commit/113f571678d61eadf17684c9aa16cdbf55cf67a1))
- **mise**: Sort tools ([`94a0dbc`](https://github.com/DevSecNinja/truenas-apps/commit/94a0dbc16ecf3b8ad3d1c701bc588c9b3407e7df))
- **deps**: Update postgres to v18 ([`0f6bede`](https://github.com/DevSecNinja/truenas-apps/commit/0f6bededc14c924e2cc419242b37dfb22d1475fd))
- **deps**: Update ghcr.io/italypaleale/traefik-forward-auth Docker tag to v4.8.0 ([`fa13881`](https://github.com/DevSecNinja/truenas-apps/commit/fa13881a9991998d2e22f54378cad3de624030d7))

### Other

- **plex**: Plex as read_only as it will break groups, so can't access media files based on PGID anymore ([`1b4f204`](https://github.com/DevSecNinja/truenas-apps/commit/1b4f20452b6a1cfa04f2a05da372eb01233ebc5f))
- **traefik**: Revert "Revert CSP for Plex" ([`20ca5b8`](https://github.com/DevSecNinja/truenas-apps/commit/20ca5b86b8c9ce76a8ed46fc4ad447e69cb6e7e0))
- **traefik**: Revert CSP for Plex ([`f5589ce`](https://github.com/DevSecNinja/truenas-apps/commit/f5589ce02c7cd1e10d3756ee5b28a8591a717cd1))
- **gatus,unifi**: Revert backup image references from nfrastack to tiredofit ([`1cfc1a5`](https://github.com/DevSecNinja/truenas-apps/commit/1cfc1a556ee191c563d2c918b284753d39f1901f))

### Refactoring

- **plex,shared**: Media access environment variables and update Plex service configuration for improved clarity and functionality ([`98ca13c`](https://github.com/DevSecNinja/truenas-apps/commit/98ca13ca1c8e68416d2f6201c13eada61dec23df))
- **traefik**: Plex middleware to replace middlewares-plex-headers with middlewares-plex-secure-headers for improved security and functionality ([`c3a4c2e`](https://github.com/DevSecNinja/truenas-apps/commit/c3a4c2e0c4808658d9d9542968531791d6f993f1))
- **plex**: Plex setup instructions to clarify initial configuration steps and remove outdated comments ([`7da3824`](https://github.com/DevSecNinja/truenas-apps/commit/7da3824d692a57969d4b6f78364408c2371a6f2c))
- **dccd**: Git sync logic in dccd.sh to support no-pull mode and improve deployment conditions ([`8ece2da`](https://github.com/DevSecNinja/truenas-apps/commit/8ece2da40bc81ebafd88953a430b08ed9701922f))

## [0.6.0] - 2026-03-29

### Bug Fixes

- **adguard,traefik**: Update Traefik router middlewares to use authentication chain ([`647527c`](https://github.com/DevSecNinja/truenas-apps/commit/647527cfbdc70bede18a8d29fd6b0a7768c2ce91))
- **echo-server,traefik**: Homepage group label for echo-server and traefik services to use 'Infrastructure' ([`19296c9`](https://github.com/DevSecNinja/truenas-apps/commit/19296c9b0e7f887b8ec9013ef4bffc8360a763a3))
- **traefik**: Update forward auth middleware address and add max response body size limit to prevent DoS ([`ea2d768`](https://github.com/DevSecNinja/truenas-apps/commit/ea2d76880f0e86f9e8197a8521ee965d2ee7bb3c))
- **adguard,gatus**: Enhance service capabilities by adding DAC_OVERRIDE and FOWNER to support file ownership changes and directory traversal ([`9491bb6`](https://github.com/DevSecNinja/truenas-apps/commit/9491bb660dca1df35739d49e9f7816284cb75ebb))
- **adguard**: Remove widget configuration from adguard service in compose.yaml ([`71bfe85`](https://github.com/DevSecNinja/truenas-apps/commit/71bfe85fd10a6b1461e23320c32251a80ab7f6b7))
- **renovate**: Update postgres group in renovate.json to include docker.io/library/postgres ([`2872d67`](https://github.com/DevSecNinja/truenas-apps/commit/2872d676beeddac0c465f37b6b128c784502dadc))
- **renovate**: Regex pattern for managerFilePatterns in renovate.json ([`6834ac2`](https://github.com/DevSecNinja/truenas-apps/commit/6834ac2f1473f2dc2dd560793923a8d019eefdab))
- **lefthook**: Update Checkov command to skip download in pre-commit configuration ([`46f1836`](https://github.com/DevSecNinja/truenas-apps/commit/46f18368902b7c892f28df0c6a037e52ba4f3de4))
- **dccd**: Enhance update_compose_files: ensure correct branch checkout before hash comparison ([`df92c6b`](https://github.com/DevSecNinja/truenas-apps/commit/df92c6b7d9bb15300fa10e077f40ef7c863b5bd4))
- **ci**: Bash doesn't expand ** globs by default ([`3fa347e`](https://github.com/DevSecNinja/truenas-apps/commit/3fa347e40be0a6abfa1d16bf567a3d2de9ee6043))
- **adguard,dccd**: ShellCheck findings ([`86ec5fe`](https://github.com/DevSecNinja/truenas-apps/commit/86ec5fea79b05772af6e0720c31016a7b17e5fbd))
- **traefik,yamlfmt**: Update yamlfmt configuration and format Content-Security-Policy in middlewares.yml ([`f681e30`](https://github.com/DevSecNinja/truenas-apps/commit/f681e30afbd050e60263e8690dd7a8d5deb79c7e))

### CI/CD

- **lefthook**: Add dotenv-linter to workflows and pre-commit hooks ([`ab2f6ad`](https://github.com/DevSecNinja/truenas-apps/commit/ab2f6ad913a734e340a0c34127f994c80516f088))
- Implement docker compose config validation in lint workflow ([`c04ace1`](https://github.com/DevSecNinja/truenas-apps/commit/c04ace12711cb52300c93768de0cc4a8b799e59d))
- Add Checkov, Trivy, and Yamllint jobs to CI workflows ([`d906b75`](https://github.com/DevSecNinja/truenas-apps/commit/d906b757d5b35bbc99a1f262372c5c2ec34c88da))
- Update actions/checkout action to v6 ([`80651e2`](https://github.com/DevSecNinja/truenas-apps/commit/80651e2ffe391599bfcadf6d9c03174db0093837))
- Update github/codeql-action action to v4 ([`cf2dc84`](https://github.com/DevSecNinja/truenas-apps/commit/cf2dc843f81de77406585c117ab7d1a76659ff62))
- Add actionlint, gitleaks, and zizmor jobs to CI workflows ([`425f875`](https://github.com/DevSecNinja/truenas-apps/commit/425f8750cf987d44eca4e18c4847aeca8859efdf))
- Update actions/checkout action to v4.3.1 ([`6f8ff1e`](https://github.com/DevSecNinja/truenas-apps/commit/6f8ff1ee6935fcca14621834780afefb4b8990ec))

### Documentation

- **architecture**: Enforce cap_drop: ALL requirement for all containers ([`ffb586e`](https://github.com/DevSecNinja/truenas-apps/commit/ffb586ec993cd55d43c4b9fd0f22032a09b0620b))
- **readme**: Add references to DevSecNinja/home and GitHub Copilot in README.md ([`b88c104`](https://github.com/DevSecNinja/truenas-apps/commit/b88c1046d5db7ad8c9eabb8829191a3317b8df4d))

### Features

- **traefik-forward-auth**: Add Traefik Forward Auth service with init container for config substitution and update middleware chains ([`ee27ae9`](https://github.com/DevSecNinja/truenas-apps/commit/ee27ae9ad5af8fcf9e6fceb31398c384299f645f))
- **adguard,echo-server**: Add capability adjustments to services for enhanced security and ownership management ([`0123ddb`](https://github.com/DevSecNinja/truenas-apps/commit/0123ddb09b248bab9369172900e9ef89a263f253))
- **homepage,shared**: Add init container for homepage to manage volume permissions and create shared env file ([`309bdad`](https://github.com/DevSecNinja/truenas-apps/commit/309bdadfae1b5efe71d89f7df1c9d378c3849d2b))
- **architecture,traefik**: Add init container for traefik to manage volume permissions ([`885f361`](https://github.com/DevSecNinja/truenas-apps/commit/885f3618461801c5b9d7a167c9d3df54e25b06ac))
- **tooling**: Add EditorConfig and VSCode settings for consistent code formatting ([`003dee1`](https://github.com/DevSecNinja/truenas-apps/commit/003dee121731fe03b65998a17fc528b6a81458ec))
- **mise,renovate**: Add Renovate datasource support for .mise.toml and update regex patterns in renovate.json ([`24a98a9`](https://github.com/DevSecNinja/truenas-apps/commit/24a98a914e58a8420d4e20f2fb76610a0ffceb97))
- **renovate**: Add GitHub Actions lint workflow and update Renovate configuration for YAML files ([`beb7c87`](https://github.com/DevSecNinja/truenas-apps/commit/beb7c87d8e597b48f5d4435160d0da7c9dc46dfe))
- **lefthook**: Add ShellCheck configuration and update YAML formatting commands ([`3e0e4fb`](https://github.com/DevSecNinja/truenas-apps/commit/3e0e4fb031fd19f716fdf4d38a2d7603077589da))
- **lefthook,mise**: Add Lefthook configuration for YAML formatting ([`12cf20e`](https://github.com/DevSecNinja/truenas-apps/commit/12cf20edfce397cafdc59c1ce5413bf7468345a3))
- **mise,yamlfmt**: Add yamlfmt configuration file and update tools section in .mise.toml ([`b7389b1`](https://github.com/DevSecNinja/truenas-apps/commit/b7389b1426eecdca0ed71b40636f9819926c7a59))

### Miscellaneous

- **deps**: Update postgres to v17.9 ([`7c1f6fb`](https://github.com/DevSecNinja/truenas-apps/commit/7c1f6fbecf2cd2e19b7f35412e2b15373aff7793))
- **deps**: Update dependency jdx/mise to v2026.3.17 ([`1b3351a`](https://github.com/DevSecNinja/truenas-apps/commit/1b3351a1044e5cc5953ff5e542c792847dab67a7))
- **renovate**: Group postgres and pgautoupgrade together ([`268f4a5`](https://github.com/DevSecNinja/truenas-apps/commit/268f4a5ff1404da09af12bb736654bc4d1891f91))
- **renovate**: Group jdx/mise together in Renovate config ([`4c608e1`](https://github.com/DevSecNinja/truenas-apps/commit/4c608e1ead9c0b6538258deeaf42a304a9b26768))
- **deps**: Pin jdx/mise-action action to 1648a78 ([`ab5c1d5`](https://github.com/DevSecNinja/truenas-apps/commit/ab5c1d5625a7f228d75a47140ff6581e738ae4ab))
- **adguard,dccd**: Autofix shellcheck: refactor variable expansion in envsubst.sh for consistency ([`91a6292`](https://github.com/DevSecNinja/truenas-apps/commit/91a62925390501a454e3c131cabcdf79834391ec))

### Other

- Apply yamlfmt formatting recommendations across YAML files ([`f910272`](https://github.com/DevSecNinja/truenas-apps/commit/f9102728799171ac7b5b1e6ba249f9bb54e3f5aa))

## [0.5.0] - 2026-03-28

### Bug Fixes

- **gatus**: Remove AdGuard DNS endpoints from configuration ([`702c0e5`](https://github.com/DevSecNinja/truenas-apps/commit/702c0e5679b1345a0d10efb2d877b2fda5ee3f30))
- **adguard,architecture**: Update architecture documentation and adjust unbound service configuration for runtime directory creation ([`9f1cbe2`](https://github.com/DevSecNinja/truenas-apps/commit/9f1cbe2d8b4b0bc7a477f7269470fc9384e27f11))
- **gatus**: Update endpoint defaults: change interval to 1m and timeout to 3s ([`7a88676`](https://github.com/DevSecNinja/truenas-apps/commit/7a8867680fa16b07c768e23349c318870d15a9d6))
- **gatus**: Comment out unused HTTP endpoints in config.yaml for clarity ([`57dc2f2`](https://github.com/DevSecNinja/truenas-apps/commit/57dc2f25fa171b7aeba811c6e59c4ccaba7fe418))

### Features

- **gatus**: Add AdGuard DNS endpoints for local and external health checks ([`f41e997`](https://github.com/DevSecNinja/truenas-apps/commit/f41e997408fbccd978c622c7ce8bba2ebfc589be))
- **adguard**: Add healthcheck canary to verify unbound configuration loading ([`3b08050`](https://github.com/DevSecNinja/truenas-apps/commit/3b08050fd7d9b3b0c433147b561751749a5d5cf2))
- **adguard**: Add adguard-init service to set ownership on data volume and configuration directory ([`7553189`](https://github.com/DevSecNinja/truenas-apps/commit/75531894fbbf00a2616884c8bd44c0835992b3e6))
- **adguard,traefik**: Add AdGuard Home configuration and integrate with Traefik ([`0191c96`](https://github.com/DevSecNinja/truenas-apps/commit/0191c96b4a0602109064ef18acd3e9c66c3fe98d))
- **gatus**: Add UniFi TCP/UDP endpoints and update alert descriptions in config.yaml ([`2c4146a`](https://github.com/DevSecNinja/truenas-apps/commit/2c4146a60d6fa67b7f5cb5c18586c2f83e640d1e))
- **dccd**: Add logging for successful pull from remote repository in update_compose_files function ([`f614f7b`](https://github.com/DevSecNinja/truenas-apps/commit/f614f7bef73496a061b43a0a9a6588a86d9f088f))

### Miscellaneous

- **deps**: Pin docker.io/library/busybox Docker tag to 1487d0a ([`8f44596`](https://github.com/DevSecNinja/truenas-apps/commit/8f44596de0a4a5ecd3b5267f2f44b211b6f28f03))

### Refactoring

- **gatus**: Gatus service to use configs for configuration file ([`1f945a0`](https://github.com/DevSecNinja/truenas-apps/commit/1f945a02292a665541dcda070fe498af6bed69ab))

## [0.4.0] - 2026-03-28

### Bug Fixes

- **dccd**: Using -prune makes find skip the directory entirely without attempting to descend into it ([`8cfe073`](https://github.com/DevSecNinja/truenas-apps/commit/8cfe07345098ffbc9adc81f4c0d6665ce20ad69c))
- **gitignore**: Update .gitignore to include comments for clarity on ignored files ([`33ca2b9`](https://github.com/DevSecNinja/truenas-apps/commit/33ca2b98af071b0bd0bc261fa0f0e65ae210f676))

### Features

- **traefik,unifi**: Add insecure-skip-verify transport for Unifi HTTPS connections ([`b2c65bf`](https://github.com/DevSecNinja/truenas-apps/commit/b2c65bf2b370ece18230efdf09113ba491f573d4))
- **traefik,unifi**: Add Unifi service configuration and update architecture documentation ([`50277e8`](https://github.com/DevSecNinja/truenas-apps/commit/50277e8e4f769e61abb5f313281f45dab46b21fc))

### Miscellaneous

- **deps**: Update twinproduction/gatus Docker tag to v5.35.0 ([`a1754b6`](https://github.com/DevSecNinja/truenas-apps/commit/a1754b61224c78e515c41052678788935d51a9a3))
- **dccd**: Exclude data and backups directories from SOPS and compose file searches ([`460e841`](https://github.com/DevSecNinja/truenas-apps/commit/460e8411f0db48fbebe1bcc6be9c7d7593b5bb8d))
- **adguard,echo-server**: Remove empty .gitkeep files from various service directories ([`da58aad`](https://github.com/DevSecNinja/truenas-apps/commit/da58aad13d1c04f53e711bb777f3134b7673ea2c))

### Refactoring

- **gitignore**: .gitignore to simplify data and backups exclusion rules ([`45980c1`](https://github.com/DevSecNinja/truenas-apps/commit/45980c1dc3f4fe912787d0dbafaecaa68ee56104))

## [0.3.0] - 2026-03-28

### Bug Fixes

- **gatus**: Update gatus-db-backup configuration for user handling and clarify comments ([`8aff8a6`](https://github.com/DevSecNinja/truenas-apps/commit/8aff8a6c499f965ecf6e1895197632b3639d431b))
- **gatus**: Remove healthcheck from Gatus service due to scratch-based image limitations ([`ba3f632`](https://github.com/DevSecNinja/truenas-apps/commit/ba3f6323788df03aca4e1378218156bac892d5f0))
- **traefik**: Remove TODO comments from Content-Security-Policy in middlewares.yml for clarity ([`0629eae`](https://github.com/DevSecNinja/truenas-apps/commit/0629eae5ee1e56354fe9b98e68d977081bfa061e))
- **traefik**: Uncomment Content-Security-Policy in middlewares.yml for improved security ([`fefd82c`](https://github.com/DevSecNinja/truenas-apps/commit/fefd82cf231cf04cb845351fee24ade456871495))
- **traefik**: Comment out Content-Security-Policy in middlewares.yml for further testing ([`2f088c6`](https://github.com/DevSecNinja/truenas-apps/commit/2f088c6bb05cb51dcd454a7ece3c92c67e971fde))
- **traefik**: Uncomment Content-Security-Policy in middlewares.yml for improved security ([`0a7643f`](https://github.com/DevSecNinja/truenas-apps/commit/0a7643f5be2f4a67aaaa54b9105e0f29b47d098a))
- **dccd**: Set permissions on decrypted secret environment files for enhanced security ([`4a7f36f`](https://github.com/DevSecNinja/truenas-apps/commit/4a7f36f15c228c9b56d2350678534d29d8cf3ffd))
- **traefik**: Adjust rate limit settings in middlewares.yml for improved performance and security; add Content-Security-Policy header for enhanced protection ([`8bc01bd`](https://github.com/DevSecNinja/truenas-apps/commit/8bc01bd76ba8fb8cdc6610a2503c4b33ed5b95e2))
- **echo-server,homepage**: Enhance echo-server and homepage services with read-only file system and tmpfs for /tmp; update Traefik access log status codes to include 599 ([`a792dc9`](https://github.com/DevSecNinja/truenas-apps/commit/a792dc9bc8c5427a7fefc2908208e1a9cbaae1c3))
- **dccd**: Enhance dccd.sh script by adding error handling and initializing SOPS binary path ([`74ed07b`](https://github.com/DevSecNinja/truenas-apps/commit/74ed07b28af3bd424144f74f5a1276eb3c0f4af6))
- **traefik**: Update traefik volume configuration to set rules directory as read-only ([`b24a75f`](https://github.com/DevSecNinja/truenas-apps/commit/b24a75ffc6b43761d7ad265e3a975a63c5d150b3))
- **traefik**: Remove TODO comment regarding data and config folder ownership in traefik service configuration ([`f292902`](https://github.com/DevSecNinja/truenas-apps/commit/f2929026c775ce65ee5ba354c5ad882996c2ddd4))
- **traefik**: Uncomment user line in traefik service configuration ([`17ea50a`](https://github.com/DevSecNinja/truenas-apps/commit/17ea50ae291f3dbcdc66e84d84c3aa479fda3745))
- **traefik**: Comment out caServer line in traefik.yml for LetsEncrypt staging server ([`2f839ea`](https://github.com/DevSecNinja/truenas-apps/commit/2f839eaf4239167932e6ebd2530b96f1aadae866))
- **traefik**: Update traefik volume configuration and uncomment caServer in traefik.yml ([`546670d`](https://github.com/DevSecNinja/truenas-apps/commit/546670d2e1e9b8fbe27945304c7b023d00e7402a))
- **echo-server,homepage**: Reduce healthcheck intervals for echo-server, homepage, and traefik services from 30s to 15s and 5s for specific checks ([`b81023c`](https://github.com/DevSecNinja/truenas-apps/commit/b81023c8480218b57480e77730a3ee63456dfccb))
- **homepage,traefik**: Set networks for homepage and traefik as internal ([`a73b334`](https://github.com/DevSecNinja/truenas-apps/commit/a73b334ac1316c190cff1a78ebe584e5ce5598c0))
- **dccd**: Improve error handling during container deployment in dccd.sh ([`cc806e8`](https://github.com/DevSecNinja/truenas-apps/commit/cc806e828ef95b54c562c1935f8242201fe589aa))
- **renovate**: Enable pinDigests in Renovate configuration ([`fb1edb8`](https://github.com/DevSecNinja/truenas-apps/commit/fb1edb85966ed8bd1c0665fca3febabf2d670695))
- **dccd**: Update default timeout for container health check to 60 seconds ([`3712de0`](https://github.com/DevSecNinja/truenas-apps/commit/3712de01db74bd39b39eb4541bd243349152510f))
- **traefik**: Force TLS 1.3 ([`0c58fc6`](https://github.com/DevSecNinja/truenas-apps/commit/0c58fc6bfa678733826d6b2e56c2537711d1f9a0))

### Documentation

- **architecture**: Add directory conventions for service layout in ARCHITECTURE.md ([`4e7ab66`](https://github.com/DevSecNinja/truenas-apps/commit/4e7ab66ee0333bdd5c50b43ac9012801aa7c480d))
- **architecture**: Add comprehensive architecture documentation outlining Compose file standards, networking isolation, and secret management ([`5b07ce4`](https://github.com/DevSecNinja/truenas-apps/commit/5b07ce427bc62e997b57196e969b18a086bdc03c))
- **readme**: Reformat benefits section in README.md for improved clarity and presentation ([`ad09259`](https://github.com/DevSecNinja/truenas-apps/commit/ad09259fe6200d523e733748b2bf2f824b309a3b))
- **readme**: Refactor benefits section in README.md for improved readability ([`29cfccd`](https://github.com/DevSecNinja/truenas-apps/commit/29cfccdecb5767f0fb1c983b0d2f6b0c56774936))
- **readme**: Add benefits section to README.md outlining key advantages of the setup ([`8dfd3cd`](https://github.com/DevSecNinja/truenas-apps/commit/8dfd3cd0f790a4195abb5180172960250d32d9dd))
- **readme**: Add homepage app to the overview and setup sections in README.md ([`5c9bc2f`](https://github.com/DevSecNinja/truenas-apps/commit/5c9bc2f77105ff8b920407a326983733e873379f))

### Features

- **gatus,traefik**: Add Gatus service configuration and update architecture documentation ([`c6d2aeb`](https://github.com/DevSecNinja/truenas-apps/commit/c6d2aebb1e744b2a4de82b62f19422a3c43ab19e))
- **traefik**: Add cap_drop directive to traefik service for enhanced security ([`814fd1f`](https://github.com/DevSecNinja/truenas-apps/commit/814fd1f2bb4366e1e0f3cba3349fd6408a013b8a))
- **echo-server,homepage**: Add pids_limit to services and update Content-Security-Policy comments for improved security and stability ([`92da8b9`](https://github.com/DevSecNinja/truenas-apps/commit/92da8b98601d61f6710641250427e95b16bd365d))
- **traefik**: Add tmpfs configuration for traefik service and ensure read-only access ([`f0656b6`](https://github.com/DevSecNinja/truenas-apps/commit/f0656b63d261e5c55363799189ca863b849adf5f))
- **echo-server**: Add healthcheck configuration for echo-server service ([`26d6ccc`](https://github.com/DevSecNinja/truenas-apps/commit/26d6ccc20f784b88b8b6326e220bd231ec9df4ca))
- **traefik**: Add ping configuration to Traefik for health checks ([`e03c7e6`](https://github.com/DevSecNinja/truenas-apps/commit/e03c7e6a7a6f394836ea5d4352a9d7bcfa104565))
- **traefik**: Add health checks for traefik and traefik-docker-proxy services ([`4067704`](https://github.com/DevSecNinja/truenas-apps/commit/40677049f19ff9bb5cd4e4bc53b1900459e6b1c5))
- **homepage**: Add health checks for homepage and homepage-docker-proxy services ([`2d4d96f`](https://github.com/DevSecNinja/truenas-apps/commit/2d4d96fe79c8acbbbd14e655f87a7dc283c22147))

### Miscellaneous

- **deps**: Update ghcr.io/gethomepage/homepage Docker tag to v1.12.1 ([`7423bd1`](https://github.com/DevSecNinja/truenas-apps/commit/7423bd1054843721b79cd1432adcf377a78aa154))
- **deps**: Pin alstr/todo-to-issue-action action to 64aca8f ([`db053df`](https://github.com/DevSecNinja/truenas-apps/commit/db053dfb3f4d0d659fde25ec29362c70e9108dfa))

### Refactoring

- **dccd**: Update_compose_files to separate Traefik and other compose files for proper deployment order ([`65cfef3`](https://github.com/DevSecNinja/truenas-apps/commit/65cfef3ecc2643bb17eb07ad0ff6246338c9b477))
- **dccd**: Logging and checksum verification in dccd.sh ([`aa2ad56`](https://github.com/DevSecNinja/truenas-apps/commit/aa2ad5698ec1c22b034fbc60defd9e237d72bd66))

## [0.2.0] - 2026-03-27

### Bug Fixes

- **homepage**: Volume path for homepage service in compose.yaml ([`af1974a`](https://github.com/DevSecNinja/truenas-apps/commit/af1974ad3b3f7aa59fd3dc14de9bb2b2d73a1b45))
- **homepage,traefik**: Remove Traefik labels from homepage-docker-proxy service and linuxserver.env from Traefik service ([`cef79d0`](https://github.com/DevSecNinja/truenas-apps/commit/cef79d0f19028af56b16b3782963b4c2d8f383fa))
- **homepage**: Remove homepage-frontend network from homepage-docker-proxy service ([`a21de17`](https://github.com/DevSecNinja/truenas-apps/commit/a21de17ba74d842860dd1f081e4a69acee2c9691))
- **traefik**: Comment out user configuration in traefik service for clarity ([`bc7a9e8`](https://github.com/DevSecNinja/truenas-apps/commit/bc7a9e86349203226b8f8dfd43366cf721593222))
- **traefik**: Remove unused compose.env file and update env_file reference in traefik compose.yaml ([`22859e3`](https://github.com/DevSecNinja/truenas-apps/commit/22859e33c0887a999acbc289d31bbb290a6508f5))
- **echo-server,traefik**: Update PUID and PGID in echo-server and traefik compose files for consistency ([`5e54c4e`](https://github.com/DevSecNinja/truenas-apps/commit/5e54c4e4163c7c70035c51d3924e985b049c1ae5))

### CI/CD

- Add GitHub workflow to convert TODOs to issues on push ([`d0ce7c4`](https://github.com/DevSecNinja/truenas-apps/commit/d0ce7c45e57856b84c1f525ee8824751beda0ffd))

### Features

- **echo-server,traefik**: Add homepage description labels for Echo-Server and Traefik services ([`76018e1`](https://github.com/DevSecNinja/truenas-apps/commit/76018e1a32c1bfe08346a446252a2d9d3f12d394))
- **traefik**: Add homepage-frontend network to traefik service ([`deab8fa`](https://github.com/DevSecNinja/truenas-apps/commit/deab8fa8345939a1e133c2cbdb2cf5238d692306))
- **echo-server,homepage**: Add homepage service configuration and related files ([`2d90427`](https://github.com/DevSecNinja/truenas-apps/commit/2d904277e451a24e71c60bfd03034b886aa9737e))
- **traefik**: Add SVLNAS redirect rules to Traefik configuration ([`a26f268`](https://github.com/DevSecNinja/truenas-apps/commit/a26f2689e76a94c3662e04b6669b68e3b5f49841))

### Miscellaneous

- **deps**: Update ghcr.io/gethomepage/homepage Docker tag to v1.11.0 ([`d893986`](https://github.com/DevSecNinja/truenas-apps/commit/d893986bfeb39a425e4c2b7981a23ad50e498552))
- **gitignore,homepage**: Add proxmox config placeholder ([`979cff4`](https://github.com/DevSecNinja/truenas-apps/commit/979cff4764586ea79093600f680c0531a792a773))
- **adguard,gatus**: Add placeholder folders for new apps ([`a26fc96`](https://github.com/DevSecNinja/truenas-apps/commit/a26fc96c49914dd809f0580af7a785464d52015d))
- **traefik**: Add TODO comment for resolving ownership issues in data and config folders ([`a52e728`](https://github.com/DevSecNinja/truenas-apps/commit/a52e72806797723a67b39aed10bae44fd613ef75))

## [0.1.0] - 2026-03-26

### Bug Fixes

- **dccd**: Enhance logging in log_image_changes function to improve clarity of deployment results ([`730aaa7`](https://github.com/DevSecNinja/truenas-apps/commit/730aaa7c470c0f068928f3bbaa0ab680eae29f34))
- **traefik**: Update CF_DNS_API_TOKEN and metadata in secret.sops.env ([`08680fe`](https://github.com/DevSecNinja/truenas-apps/commit/08680fe32db2365322dc9d3d0ecd980cbedc08ad))
- **echo-server,traefik**: Update environment variable files to use .env and add comments for clarity ([`bc672f6`](https://github.com/DevSecNinja/truenas-apps/commit/bc672f6d50d290454063bb90d3552f1f7dd1e311))
- **traefik**: Use production Lets Encrypt and update accessLog statusCodes to list ([`b2317fd`](https://github.com/DevSecNinja/truenas-apps/commit/b2317fdaf990a1ada43dcbba5e22dcaebd0882f2))
- **dccd,traefik**: Update environment variable references to use .env instead of secret.env ([`a9486d3`](https://github.com/DevSecNinja/truenas-apps/commit/a9486d3cc6fd1586ef33fed9fc343e2456ab48e2))
- **traefik**: Remove HOST_HTTP_PORT and HOST_HTTPS_PORT from traefik compose environment ([`4332885`](https://github.com/DevSecNinja/truenas-apps/commit/4332885f141ecf5a215f37064e4ae89e14e15578))
- **dccd**: Update decryption function to handle all *.sops.env files ([`1a78ea3`](https://github.com/DevSecNinja/truenas-apps/commit/1a78ea3d3221e2b12ad7260f9f223ecc812350b0))
- **dccd**: Update SOPS installation directory handling in dccd.sh ([`4f88cab`](https://github.com/DevSecNinja/truenas-apps/commit/4f88cab98d1fa1ffa2a6730d0c688ab263296bec))
- **dccd**: Improve error handling for SOPS binary installation in dccd.sh ([`e1c9c59`](https://github.com/DevSecNinja/truenas-apps/commit/e1c9c591fe51d49db66143393082952439fe0b30))
- **echo-server**: Update environment variable references in echo-server configuration ([`2d44ea1`](https://github.com/DevSecNinja/truenas-apps/commit/2d44ea15595555adddafa943c9246322f245dc13))
- **dccd**: Log message formatting for excluded apps in redeploy function ([`534dbc7`](https://github.com/DevSecNinja/truenas-apps/commit/534dbc7601da5724e8597029d4e7d784a69a682d))
- **dccd**: Update usage comment for TrueNAS Scale ([`d209900`](https://github.com/DevSecNinja/truenas-apps/commit/d209900a1c5e1d7aae4b1522f6c62aa1789955fa))
- **dccd**: Update dccd.sh with usage instructions ([`0a984f1`](https://github.com/DevSecNinja/truenas-apps/commit/0a984f19798cece63689931289a5967e0dd2acee))
- **dccd**: Update log file name to include username for per-user logging ([`79a8108`](https://github.com/DevSecNinja/truenas-apps/commit/79a810810fe7cbfc519cf304b715f744be2878e4))
- **dccd**: Make sudo conditional ([`ddd2e46`](https://github.com/DevSecNinja/truenas-apps/commit/ddd2e46b7c18bbf30c8956ea3265ce07e6d00656))
- **dccd**: Stderr redirection to log file for improved error logging ([`2aa2191`](https://github.com/DevSecNinja/truenas-apps/commit/2aa21917450ef5ce3cfb9a17ae217e9b027d5bb6))
- **dccd**: Add sudo to docker call ([`b870226`](https://github.com/DevSecNinja/truenas-apps/commit/b870226f6723f606e20991ce131e335d2cb0c3b7))
- **dccd**: Add sudo command to prune ([`c3382e0`](https://github.com/DevSecNinja/truenas-apps/commit/c3382e09971071871ced31d165d688a254330d74))

### Documentation

- **readme**: Update acknowledgments in README.md to include additional projects and their roles ([`dfef1bd`](https://github.com/DevSecNinja/truenas-apps/commit/dfef1bd5cde53b9e4ceb00b72a41e611f059e866))
- **readme**: Update README.md for improved clarity and structure; add TrueNAS logo ([`be63ad6`](https://github.com/DevSecNinja/truenas-apps/commit/be63ad68b3a9725e4ccb1f2c398004cd2ceeb2de))
- **readme**: Add initial README.md with project overview, setup instructions, and acknowledgments ([`3f45314`](https://github.com/DevSecNinja/truenas-apps/commit/3f45314e57d231cb4f1ea7682b59a462e2747013))

### Features

- **dccd**: Add functions to log Docker image changes during redeployment ([`9781385`](https://github.com/DevSecNinja/truenas-apps/commit/978138596a924f8196a08c991aca4935bb92c5dd))
- **dccd**: Add wait timeout option for redeploying TrueNAS apps ([`2903512`](https://github.com/DevSecNinja/truenas-apps/commit/29035122ab8f90354f22f14d48021c70f7af0bc1))
- **echo-server,traefik**: Add Traefik configuration for echo-server and define external network ([`594dd64`](https://github.com/DevSecNinja/truenas-apps/commit/594dd64d9bbb20887de6e371bf8848bfb431ab7a))
- **mise,traefik**: Add Traefik configuration files and environment setup ([`1fa8a5b`](https://github.com/DevSecNinja/truenas-apps/commit/1fa8a5bc78e77bf58443baf5abf9b2f5003ad607))
- **dccd**: Add SOPS_AGE_KEY_FILE support for Age private key in dccd.sh ([`94d6840`](https://github.com/DevSecNinja/truenas-apps/commit/94d684003585cb7ecbdb5e7ba57aa580f2c9d006))
- **echo-server,gitignore**: Add encrypted secrets to secret.sops.env and update .gitignore ([`eb1c274`](https://github.com/DevSecNinja/truenas-apps/commit/eb1c2742976d392e756b6ed2c0b538ad563146b0))
- **dccd**: Add support for custom SOPS installation directory in dccd.sh ([`285d583`](https://github.com/DevSecNinja/truenas-apps/commit/285d583b5d379867a442781747774f679852ff03))
- **dccd**: Add logging for missing SOPS files and restore ownership in update_compose_files ([`446cd71`](https://github.com/DevSecNinja/truenas-apps/commit/446cd7186c192d2b7dd8114d660f3a3fd9a5f612))
- **dccd,renovate**: Add SOPS support for secret decryption and update configuration files ([`3f346ad`](https://github.com/DevSecNinja/truenas-apps/commit/3f346ad7413be2f8fe5cce72c505cdb76fcdfd56))
- **echo-server**: Add user environment variables for echo-server configuration ([`8a5662d`](https://github.com/DevSecNinja/truenas-apps/commit/8a5662d4fec91c1ca39b6c2b1ec77442fb193817))
- **echo-server**: Add environment variable files for echo-server configuration ([`ff5862c`](https://github.com/DevSecNinja/truenas-apps/commit/ff5862c355ccdde0565aa6ce30f2bee349ba3ec8))
- **dccd**: Add support for HTTPS Git URLs in update_compose_files function ([`154a961`](https://github.com/DevSecNinja/truenas-apps/commit/154a961747e98068ef9fd4d8e9d442b321458f1a))
- **dccd**: Add FORCE option to skip hash check during redeploy ([`a3007c2`](https://github.com/DevSecNinja/truenas-apps/commit/a3007c2567b358174506b914c260266ecdd835ef))
- **dccd**: Implement TrueNAS Scale mode for app deployment in dccd.sh ([`31bcd82`](https://github.com/DevSecNinja/truenas-apps/commit/31bcd82ee00ce2239c48384e99dec663e595959f))
- **dccd**: Add Cont Deployment script for Docker ([`358956d`](https://github.com/DevSecNinja/truenas-apps/commit/358956d53913da04d7e8f1ee7cc4977ef62dfda8))
- **renovate**: Add renovate.json ([`96565fa`](https://github.com/DevSecNinja/truenas-apps/commit/96565fa590bc12be9de7d55010540bd4f7f48a8d))
- **echo-server**: Add basic echo-server app ([`468807a`](https://github.com/DevSecNinja/truenas-apps/commit/468807a07177b67fc83d0c7dc08ffed6ef7ceef6))
- Add license ([`03c2d76`](https://github.com/DevSecNinja/truenas-apps/commit/03c2d767637a74e004dfccf09b0f699901bc9a44))

### Miscellaneous

- **deps**: Update traefik Docker tag to v3.6.12 ([`4b24140`](https://github.com/DevSecNinja/truenas-apps/commit/4b24140826ec94f8a65919e48c02d4ecded132c7))
- **gitignore**: Ignore bin dir ([`da981b3`](https://github.com/DevSecNinja/truenas-apps/commit/da981b3d70cb3c71e114053dc537e168335d1f99))
- **echo-server**: Add empty sops file for testing ([`c9b26cd`](https://github.com/DevSecNinja/truenas-apps/commit/c9b26cd42442d410f9721128f868b8cd6197d576))
- **echo-server**: Add .gitkeep file to echo-server config directory ([`7c2e2b4`](https://github.com/DevSecNinja/truenas-apps/commit/7c2e2b4604d69c5387a528e8067b82b0d8774c84))
- **dccd**: Redirect stderr to log file for better error tracking ([`83d6a12`](https://github.com/DevSecNinja/truenas-apps/commit/83d6a12122dc93ff66fc85f8949784b2a6b80040))
- **deps**: Update mendhak/http-https-echo Docker tag to v40 ([`e0e4c69`](https://github.com/DevSecNinja/truenas-apps/commit/e0e4c698f7f96fbd78b3da935915ac456754b5ff))
- **deps**: Update mendhak/http-https-echo Docker tag to v40 ([`39d4e0e`](https://github.com/DevSecNinja/truenas-apps/commit/39d4e0eb625d911e84129df0b7791ba405cba339))

### Other

- **deps**: Revert "Update mendhak/http-https-echo Docker tag to v40" ([`8e54216`](https://github.com/DevSecNinja/truenas-apps/commit/8e5421648b7db2cecbf9dd344f96e439bfdaeba1))

### Refactoring

- **dccd**: Get_project_image_info function to improve image retrieval using docker inspect ([`b060f3b`](https://github.com/DevSecNinja/truenas-apps/commit/b060f3be704002a6843bcdd0152750fbd09eee44))
- **vscode**: VSCode settings to enhance file management and exclusion patterns ([`d713327`](https://github.com/DevSecNinja/truenas-apps/commit/d713327b68ad860efedb4f8934b01685c351ea6f))
- **renovate**: Migrate config renovate.json ([`858d028`](https://github.com/DevSecNinja/truenas-apps/commit/858d028d5b28286f27a684f8b538ffa13586eacd))
- **dccd,echo-server**: Environment variable files and update usage instructions for echo-server ([`a3aa1fb`](https://github.com/DevSecNinja/truenas-apps/commit/a3aa1fb205a1787f08af390efdc034a2169866b4))
