# Branch archive, 2026-12-07

On 2026-12-07 this repository carried 363 branches besides `main`. The
2026-09-21 clear-out below never ran its deletions, so its 122 branches were
still there, and the work-order runs had added more than 200 since. By family:
`order/*` 212, `integrate/*` 51, `probe/*` 19, `server/*` 13, `ux/*` 11, `wt/*` 11, `client/*` 10, `ops/*` 7, `spine/*` 5, `test/*` 4, `work/*` 4, `spec/*` 3, `base/*` 2, `contract/*` 2, `cursor/*` 2, `review/*` 2, `archive/*` 1, `fix/*` 1, `measure/*` 1, `overnight/*` 1, `probe-branch-test/*` 1.

None had an open pull request. Counted against `main`: 16 were already in its
history and 158 more had every file they changed present in it, which is what a
squash merge leaves behind. The other 188 were earlier rounds of work that
later landed in a revised form (`r2`, `t`, `b` reruns of the same order),
probes, and UX spikes that `uxprogram-kit/kit/PROGRAM.md` says are never
merged. All of them were deleted.

Nothing was thrown away. Every tip listed below, the old anchor
`archive/workshop-2026-09-21` included, is a parent of commit
`102d055196b49f9b54650c735f811a7b3969d53a`, held by the signed tag
`branch-archive-2026-12-07`. Its tree is main's and it carries no change of its
own. `tool/prune_branches.sh` now reads that tag. The three tags `ux-A-c1`,
`ux-B-c1` and `ux-C-c1`, which marked the end of the UX program's first cycle,
were deleted with the branches; their commits are reachable from the same tag.
Every `v*` release tag and `provenance-2026-12-07` were kept.

The anchor is made the same way each time: a commit with main's tree whose
parents are main and every branch tip not already in main, then a signed tag:

    git commit-tree "$(git rev-parse origin/main^{tree})" -p origin/main \
        $(for s in <tips>; do printf -- '-p %s ' "$s"; done) -m "archive: ..."
    git tag -s branch-archive-<date> <that commit> -m "..."
    git push origin branch-archive-<date>

To bring a branch back:

    git fetch origin tag branch-archive-2026-12-07
    git push origin <commit>:refs/heads/<name>

| Branch | Commit |
| --- | --- |
| `archive/workshop-2026-09-21` | `51f1a85b405d` |
| `base/run136` | `77660b097c99` |
| `base/run138` | `fbeeea098528` |
| `client/board-geometry` | `a53b7b90c636` |
| `client/board-tests` | `8b227f73322a` |
| `client/board-widget` | `4f85646935db` |
| `client/release-signing` | `b3e3ff1a6b5a` |
| `client/room-connection` | `fb9df7b1ddad` |
| `client/screenshot-lag` | `32e62ad7bf8d` |
| `client/shell` | `5f9fefa591d7` |
| `client/wire-codec` | `31830eb2d526` |
| `client/wire-codec-tests` | `ddd04ba05210` |
| `client/ws-transport` | `4d42615c4fb5` |
| `contract/651-run151` | `ea1e13a868c1` |
| `contract/654-run152` | `2c1750f94902` |
| `cursor/home-ui-felt-die-9a17` | `61f02195d1a5` |
| `cursor/setup-cloud-agent-environment-edc6` | `494dac5756c5` |
| `fix/static-gate-format` | `2d010d493f76` |
| `integrate/board` | `fd6d056d86c6` |
| `integrate/client-codec` | `cf6316e0551b` |
| `integrate/client-connection` | `d7670e67532e` |
| `integrate/no-such-room` | `99bfee6b211f` |
| `integrate/privacy` | `f2456f87aa2f` |
| `integrate/room-presentation` | `e1424f13661d` |
| `integrate/room-screen` | `c647a77c18e6` |
| `integrate/run103-timer` | `09177374083d` |
| `integrate/run144` | `04e14876e874` |
| `integrate/run148b` | `b9f524825c4f` |
| `integrate/run149b` | `5cf28c1274f9` |
| `integrate/run149d` | `1033dd9d975e` |
| `integrate/run152` | `283f6fa2439d` |
| `integrate/run152-653` | `e8472ab36a85` |
| `integrate/run152-655` | `469fbca9ff13` |
| `integrate/run152-656` | `6ee83c00132c` |
| `integrate/run152b` | `3ee376c7d46e` |
| `integrate/run19` | `effd27613c61` |
| `integrate/run20` | `dd7ef17f56c1` |
| `integrate/run21` | `c4a9d62bd3e0` |
| `integrate/run22` | `dfc0f4e05620` |
| `integrate/run23` | `c45f7df43909` |
| `integrate/run24` | `555e8689a220` |
| `integrate/run25` | `74dd6e69af42` |
| `integrate/run26` | `4c3f3e05238e` |
| `integrate/run27` | `e4b2f2a8ba96` |
| `integrate/run28` | `d4f2b9f26790` |
| `integrate/run29` | `7bdd8f789bc5` |
| `integrate/run30` | `cb8b09b7faff` |
| `integrate/run31` | `142d9eb5ec24` |
| `integrate/run32` | `b8d46a68b917` |
| `integrate/run33` | `0d6c67e49ac7` |
| `integrate/run34` | `69391468d4b0` |
| `integrate/run39` | `bc8634385e48` |
| `integrate/run44` | `f906c88abd92` |
| `integrate/run44-client2` | `cebd45113deb` |
| `integrate/run45-139` | `813be6ded048` |
| `integrate/run46` | `d6dc9f17f6cc` |
| `integrate/run47` | `5ae7cb88527b` |
| `integrate/run48` | `6567fc8dd518` |
| `integrate/run69` | `68469147e043` |
| `integrate/run70` | `b2fddb9535ee` |
| `integrate/run71` | `ac19bb3b416e` |
| `integrate/run72` | `caf414275fb7` |
| `integrate/run79` | `5a6c847cc953` |
| `integrate/run79b` | `7f1da7781942` |
| `integrate/run79c` | `0248df663cc4` |
| `integrate/run79d` | `6d5c61295cc4` |
| `integrate/run91-client` | `c84fcc3054bd` |
| `integrate/run91-server` | `6bc521d43533` |
| `integrate/turn-loop` | `d754ebbd6933` |
| `measure/x53-chip` | `1c842bc4184b` |
| `ops/app-links` | `af9df92739c2` |
| `ops/compose-environment` | `2f8681809ce5` |
| `ops/deploy-per-environment` | `37d6d316a35b` |
| `ops/screenshot-join` | `db4341d3843d` |
| `ops/screenshot-nav` | `135ee30eeacc` |
| `ops/store-graphics` | `051632f6f3b1` |
| `ops/store-graphics-r3` | `c566add2351a` |
| `order/116-reconnect-stall` | `5f393a34f382` |
| `order/120-turn-timer-proof` | `c809bc218f0c` |
| `order/128-store-screenshots` | `43454dfd8ca5` |
| `order/129-app-icon` | `da2de856c6bc` |
| `order/130-wt` | `c9d166e645f7` |
| `order/131-wt` | `40248944a0ec` |
| `order/132a-wt` | `686a747350e2` |
| `order/132b-wt` | `e5fc125f0a17` |
| `order/133-wt` | `24f1d3a1cb24` |
| `order/134-wt` | `83d59d27c84f` |
| `order/135-wt` | `c1431d7b3763` |
| `order/136-wt` | `70f962ef8e33` |
| `order/137-wt` | `8578fc881e9a` |
| `order/138-wt` | `16db70a08366` |
| `order/139-wt` | `483597b72c6b` |
| `order/140-wt` | `21bca99ac7e7` |
| `order/141-wt` | `4bc06d0b5483` |
| `order/142-wt` | `17a00118c6aa` |
| `order/143-wt` | `618c833ecca1` |
| `order/147-wt` | `be8707227c78` |
| `order/151-wt` | `32e695b40184` |
| `order/223-play-surface` | `28e25d3d80f4` |
| `order/223r2-play-surface` | `0f709294fc4e` |
| `order/224-play-surface-tests` | `db62b0c1f7aa` |
| `order/224r2-play-surface-tests` | `c49886024d8d` |
| `order/233-game-stats-tests` | `26c99d17e584` |
| `order/234-rematch-server` | `3952bbf856b5` |
| `order/235-rematch-server-tests` | `abdd8d6f8b64` |
| `order/236-feedback-wiring` | `d28ab242e144` |
| `order/236r1-no-move-beat` | `834809febb6e` |
| `order/237-feedback-wiring-tests` | `8731ae89eb6d` |
| `order/238-idle-die-face` | `f02f805b3971` |
| `order/240-state-captures` | `ca43a2ecb2e3` |
| `order/243-end-card` | `da8e93ed717c` |
| `order/244-end-card-tests` | `8656840edc30` |
| `order/245-no-move-beat-tests` | `60c8568200cc` |
| `order/246-rematch-client` | `61d5623ace3c` |
| `order/247-rematch-client-tests` | `26cf2b447066` |
| `order/247r1-rematch-client-tests` | `ecc57b5e4d44` |
| `order/248-seat-identity` | `450819dd27db` |
| `order/249-seat-identity-tests` | `b2754955bb72` |
| `order/250-play-header` | `ac19bb3b416e` |
| `order/251-play-header-tests` | `e0a100359702` |
| `order/251r1-play-header-tests` | `096373007163` |
| `order/252-token-travel` | `5e2d91aedbc5` |
| `order/253-token-travel-tests` | `9ab1e2dd1b01` |
| `order/313-motion-loser-seat` | `498d78d1d910` |
| `order/316-leave-table-client` | `5e34aea8b385` |
| `order/317-leave-table-client-tests` | `710152a41e92` |
| `order/318-stills-leave-table` | `4857eabf08ef` |
| `order/319-protocol-conformance` | `1d1e63657776` |
| `order/320-protocol-19-server` | `48ae92ef0434` |
| `order/321-protocol-gate` | `b1a4d2be8781` |
| `order/339-large-text-fits` | `8fb1d6f5afda` |
| `order/340-lobby-pills` | `58225ece5bed` |
| `order/341-lobby-pills-tests` | `1a66199181e5` |
| `order/344-end-card-large-text-tests` | `08e11e1fb416` |
| `order/345-x52-x53-measure` | `693ec7eebe17` |
| `order/346-x52-x53-measure-2` | `ce5c25ad3fb3` |
| `order/347-lobby-names-large-text` | `c412e6d571b5` |
| `order/348-rig-chip-probe` | `ec6a6e8a30b4` |
| `order/349-x54-home-chip-measure` | `3119114144ca` |
| `order/358-roll-queue-engine` | `32cc64df1836` |
| `order/359-roll-queue-engine-tests` | `3d83ebd8ee53` |
| `order/360-roll-queue-server` | `5394a8e55fd5` |
| `order/361-roll-queue-server-tests` | `ce607651508f` |
| `order/362-roll-queue-client-model` | `242b8aa4101d` |
| `order/363-roll-queue-client-model-tests` | `acf663bd7cb6` |
| `order/364-server-tests-queue` | `9bafe354afa9` |
| `order/380-dead-mark-tests` | `a5b7c5a6753f` |
| `order/381-dead-mark` | `afceaece61da` |
| `order/382t-second-spend-test` | `098fa4ee4104` |
| `order/383t-guard-release-test` | `479f2cbc64b2` |
| `order/384-safe-cue-tests` | `5704a7f34263` |
| `order/386-shared-cell-tests` | `a3462f4ac0b6` |
| `order/387-shared-cell` | `2bb5b61c43db` |
| `order/388-x53-budget-probe` | `9fcdf7e82a9d` |
| `order/393-shape-probe` | `9ffa7084f3df` |
| `order/398-tests` | `45327293eb4b` |
| `order/399-impl` | `9153264a1e17` |
| `order/401-end-four-tiles` | `33b59194aeda` |
| `order/402-board-nav-inset-tests` | `ee0717e8783e` |
| `order/404-die-marks-tests` | `b2daaf4eb407` |
| `order/405-die-marks` | `1825b5cf3de4` |
| `order/408-tests` | `f952da045eca` |
| `order/411-tests` | `dc40c9a78791` |
| `order/412-impl` | `4f310d3993d7` |
| `order/413-tests` | `089f2cc814c7` |
| `order/417-automove-tests` | `1cff314b5028` |
| `order/420-tray-tests` | `04c6e7c09f0f` |
| `order/424-protocol-status` | `3835778abe88` |
| `order/425-end-verify-in-view` | `0d453d955e04` |
| `order/426-timer-tests` | `73a5ba8d91e0` |
| `order/427-timer-server` | `32304946c2fb` |
| `order/428-timer-client` | `5175ffae30f2` |
| `order/429-win-card-tests` | `1ef7100d6f79` |
| `order/431-timer-played-shots` | `12b00a28f106` |
| `order/438-sweep30-shots` | `af1c8add7204` |
| `order/478-quick-chat-server` | `d805bd7547a9` |
| `order/479-quick-chat-server-tests` | `bceaf93095c3` |
| `order/480-quick-chat-client` | `793490d8335f` |
| `order/481-quick-chat-client-tests` | `98b736d7194d` |
| `order/482-quick-chat-frames` | `caf236557d44` |
| `order/520-sweep36-tests` | `ec6e679ba5a1` |
| `order/540-c540-impl` | `cbe75d295095` |
| `order/541-c540-tests` | `377244927a85` |
| `order/543-c542-tests` | `d9ddaed40215` |
| `order/544-x138-impl` | `ea189a87f594` |
| `order/545-x138-tests` | `db9812e0ef05` |
| `order/546-still-111-fixture` | `0fb636b9a793` |
| `order/560-c560-impl` | `ca4dc757b964` |
| `order/561-c560-tests` | `58aeeeb9dd19` |
| `order/562-motion-no-move-timing` | `8fe78f2ffc3e` |
| `order/563-c560-fixtures` | `d98b984f4133` |
| `order/564-c560-frames` | `72758ddb9da9` |
| `order/567-capture-settle` | `68a82d5aabbb` |
| `order/578-gloat-captures-from-real-games` | `286dd635397d` |
| `order/579-c579-impl` | `b7e6ba75cc97` |
| `order/579t-c579-tests` | `5ac24054d42d` |
| `order/580-reconnect-loser-from-real-game` | `d5c81e8ca1af` |
| `order/590-run136` | `4550c4006085` |
| `order/590t-run136` | `b6dc74073286` |
| `order/590t2-run136` | `41dde6d023f5` |
| `order/591-run136` | `181ab1b6cc26` |
| `order/591t-run136` | `8d93f9edea87` |
| `order/592-run136` | `a4dec7564151` |
| `order/592t-run136` | `05740f524bce` |
| `order/593-run136` | `624b282c1901` |
| `order/594-run136` | `3a3a8ce0fbec` |
| `order/618-run141` | `a50d7cff2093` |
| `order/618t-run141` | `a2a4880a3e71` |
| `order/628-run143` | `02c8c599bc25` |
| `order/631-run143` | `eb4df6064e30` |
| `order/632-run144` | `82d9f6781a94` |
| `order/632t-run144` | `7207e2dfcdbd` |
| `order/641-r2-run149` | `e34d67ed5845` |
| `order/641-r3-run150` | `bf7e98ed81af` |
| `order/641t-r4-run149` | `813712f9574a` |
| `order/641t-r6-run150` | `b4a067dc4b33` |
| `order/645-run149` | `1b7bbc7f4f2c` |
| `order/648-run151` | `e0df3ba708dd` |
| `order/648t-run151` | `cbfc9fb8242a` |
| `order/649-run151` | `7550a8637f67` |
| `order/649t-run151` | `47f7f33c4dfb` |
| `order/650-run151` | `3f408418285a` |
| `order/650t-run151` | `f457c772b5af` |
| `order/651-run151` | `ed36535ed5ef` |
| `order/651t-run151` | `cd7bd3d2bfbf` |
| `order/652-run151` | `fa98972e9fa2` |
| `order/652t-run151` | `7490dcd72b08` |
| `order/653-run151` | `e8c90f1654be` |
| `order/653t-run151` | `0098e34e341f` |
| `order/654-run152` | `cffefbaf7036` |
| `order/654t-run152` | `cbfa155cb1b3` |
| `order/655-run152` | `44d8de5a1da3` |
| `order/655t-run152` | `71bb2ddbeaa8` |
| `order/656-run152` | `861a1e206d37` |
| `order/656t-run152` | `785df9beac14` |
| `order/657-run153` | `4a8f60916f01` |
| `order/657t-run153` | `2aa6d32da882` |
| `order/660-run154` | `4ac21d5eebdd` |
| `order/660t-run154` | `46cfa9711dbf` |
| `order/661-run154` | `969063967bba` |
| `order/661t-run154` | `81863796c073` |
| `order/662-run154` | `2a3baeb60c14` |
| `order/662t-run154` | `1b659f3e9516` |
| `order/664-run154` | `9263e0d18055` |
| `order/665-run154` | `88879901d8cd` |
| `order/667-run155` | `ea864ea3ac6f` |
| `order/667t-run155` | `90953f3a9326` |
| `order/670t-run156` | `afdaa2ab5331` |
| `order/680-run161` | `150da83a3f6a` |
| `order/681-run161` | `2bc2c0f337a7` |
| `order/684-run164` | `0dc0c7a888b8` |
| `order/684t-run164` | `774ecc23fac4` |
| `order/685t-run164` | `b34b0a566f7c` |
| `order/686-run164` | `68d4161a657a` |
| `order/686t-run164` | `0889e857e3a2` |
| `order/688-run165` | `d7c5c473dbe0` |
| `order/688t-run165` | `04aae3b0b658` |
| `order/689t-run165` | `3a5b29e451e3` |
| `order/690t-run165` | `54050c3f7762` |
| `order/691t-run165` | `e60de8f08e7d` |
| `order/692-run165` | `2d790791f5fc` |
| `order/692t-run165` | `7a91995ba171` |
| `order/693t-run165` | `f839aa7241ed` |
| `order/694t-run165` | `4ccaa2808ea9` |
| `order/695t-run165` | `64f0bc94cdfe` |
| `order/696-run166` | `4a21aa23c851` |
| `order/696t-run166` | `acc8821316f8` |
| `order/697t-run166` | `0d58c9239f2a` |
| `order/698s-run166` | `9d9d43b180ea` |
| `order/699t-run166` | `6db365fb481a` |
| `order/700-open-rooms-server` | `46be59b4cdd8` |
| `order/700t-open-rooms-tests` | `4c976020c3b7` |
| `order/701-two-button-home` | `64b17d6419db` |
| `order/701t-home-tests` | `92558c646bcb` |
| `order/702t-probe-audit` | `8f3c97763749` |
| `order/704-fair-check` | `6b7edf5ae67b` |
| `order/704t-fair-check-tests` | `fcd70f4eb991` |
| `order/705-computer-seats` | `3b6d9b3669d4` |
| `order/705t-computer-seats-tests` | `9a91ed807aa0` |
| `order/706-seats-lobby` | `08022d76b602` |
| `order/706t-seats-lobby-tests` | `a93513e9cc13` |
| `order/707-pre-roll` | `35bd4d940f09` |
| `order/707t-pre-roll-tests` | `f1de8ffe632f` |
| `order/711-privacy-text` | `beb7fd5e2c94` |
| `order/711t-privacy-text-tests` | `67c89d73a7fd` |
| `order/712t-captures` | `90e7326a10f0` |
| `order/718-link-probe-two-button-home` | `622246bc9139` |
| `order/turn-timer-expiry` | `1db2dc1e0ccb` |
| `order/x211-contract` | `f47121d144b8` |
| `overnight/1124` | `a2043221ea4c` |
| `probe-branch-test` | `c4a93fe38c85` |
| `probe/641-gradonly-run149` | `ec009f22cf41` |
| `probe/641-shadowonly-run149` | `d85352c2742b` |
| `probe/646-641-run150` | `1ccd376c9b7b` |
| `probe/motion-all-A` | `8cda29df3f23` |
| `probe/motion-all-B` | `d49f6c6f3562` |
| `probe/motion-ar2-s3` | `f5663c57317d` |
| `probe/motion-ar2-v1` | `7307a9e4a9db` |
| `probe/motion-ar2-v2` | `e0fc90b46c1b` |
| `probe/motion-ar2-v3` | `9251585409b4` |
| `probe/motion-ar2-v4` | `d3d2a31f1fe7` |
| `probe/motion-ar2-v5` | `641fc663ccc1` |
| `probe/perf-run143` | `a8e300881a22` |
| `probe/perf-run143b` | `def2431bdf52` |
| `probe/perf-run144` | `def2431bdf52` |
| `probe/perf-run149` | `c2527b311bf0` |
| `probe/perf-run149-base` | `d2c15282133a` |
| `probe/run148-no641` | `f41848def0b0` |
| `probe/talkback-run142` | `b05ef57bc539` |
| `probe/talkback-run143` | `4b14f8e8ce61` |
| `review/684-run164` | `ea2410423b08` |
| `review/686-run164` | `6c0609232f37` |
| `server/container-deploy` | `d00eeffbd779` |
| `server/dice-steering` | `1d37ef5169d1` |
| `server/fairness-lobby` | `ae3162c9eae8` |
| `server/fairness-tests` | `373c370c0c4e` |
| `server/fairness-tests-r2` | `03972f9d51a8` |
| `server/room-registry` | `1ba7e64e9b40` |
| `server/set-seed-no-such-room` | `03dfa9d96d36` |
| `server/simulator` | `f1c97fc70f8f` |
| `server/turn-after-start-r2` | `dd7ef17f56c1` |
| `server/turn-after-start-tests` | `d2f6f3b56c1e` |
| `server/turn-loop` | `c94826f57581` |
| `server/turn-loop-tests` | `32056d3bc25b` |
| `server/wire-layer` | `de805584bff2` |
| `spec/634-run146` | `2dd10e3ab958` |
| `spec/rematch` | `8f95fbf30759` |
| `spec/turn-after-start` | `8835dc3f3786` |
| `spine/face-engine` | `4e94fb83f594` |
| `spine/face-in-intention` | `7e42b920d3b4` |
| `spine/face-tests` | `423143284c6d` |
| `spine/fair-dice` | `6c2528c66e7e` |
| `spine/specs-and-verifier` | `043ca5dfd09c` |
| `test/app-links` | `dfa8348a7e5b` |
| `test/dice-oracle-window` | `01a2d267fd21` |
| `test/room-connection` | `f62f179153fa` |
| `test/snapshot-rulings` | `958be1583d22` |
| `ux/A-c1` | `a5364a9ba6b0` |
| `ux/B-c1` | `f1a7db7722a3` |
| `ux/C-c1` | `a65af26343de` |
| `ux/D-c1` | `6288fea3e90f` |
| `ux/program` | `7b0b5e6607bd` |
| `ux/spike-A-c1-board-lobby` | `64498759a08e` |
| `ux/spike-A-c1-die-create` | `8e181a7b9f42` |
| `ux/spike-A-c1-swipe-leave` | `09dc4ac6b64d` |
| `ux/spike-B-c1-hand-scheme` | `c07a1adb977b` |
| `ux/spike-B-c1-neon-underfelt` | `a40e75b8ddd4` |
| `ux/spike-C-c1-forced-chain` | `01e69c35fd73` |
| `work/093` | `05edd4f68c60` |
| `work/097` | `a60e7a41f43a` |
| `work/106` | `49f82014fbcb` |
| `work/106b` | `c9562fcd8731` |
| `wt/079` | `9a4ca0567244` |
| `wt/080` | `a46d7c590a13` |
| `wt/081` | `8846e0fde1ca` |
| `wt/081b` | `3a95d795540c` |
| `wt/083` | `dc849fb2d98d` |
| `wt/084` | `e0d6111c86bb` |
| `wt/085` | `a83afc8a6037` |
| `wt/086` | `630a06eb47ce` |
| `wt/087` | `3905031a7bbc` |
| `wt/applinks-merge` | `39e15210f8a5` |
| `wt/blind2581` | `a2b6e13a5c1e` |

# Branch archive, 2026-09-21

On 2026-09-21 this repository carried 122 branches besides `main`. They were
the working surface of two build systems that ran side by side: the work-order
runs, which name their branches `order/*`, `work/*`, `wt/*` and `integrate/*`,
and the UX program, which names its branches `ux/*`. Both merge through
squashed pull requests, and neither deletes the branch afterwards, so the list
grew by roughly one branch per order and never shrank.

Counted against `main` as it stood that morning: 94 were already in it, 17 were
the pre-squash originals of pull requests that had already landed, 6 were UX
program spikes, which `uxprogram-kit/kit/PROGRAM.md` says are never merged, and
5 carried something `main` had never seen. Four of those five were merged that
day: the three `ux/*` branches, which are one lineage, and the cloud agent
environment from pull request 38. The fifth was wire-smoke diagnostics for a
reconnect stall that the resume watchdog had already closed, and it was left
where it was. Every other branch was deleted.

Nothing was thrown away. Every tip listed below is a parent of one commit,
`archive/workshop-2026-09-21`, which carries no change of its own: its tree is
main's and its only job is to keep those commits reachable once the branches
are gone.

An anchor like this belongs on a tag rather than a branch, and moving it is one
command from a checkout that can write tags:

    git tag -a workshop-archive-2026-09-21 origin/archive/workshop-2026-09-21 \
        -m "Every branch besides main as of 2026-09-21, kept reachable"
    git push origin workshop-archive-2026-09-21
    git push origin :archive/workshop-2026-09-21
    # then point ARCHIVE_REF in tool/prune_branches.sh at the tag

`tool/prune_branches.sh` is what clears the branch list. It refuses to delete a
branch whose tip is reachable from neither the anchor nor `main`, so it cannot
be the thing that loses work, and it prints the plan unless given `--yes`.

To bring a branch back:

    git fetch origin
    git branch <name> <commit>       # the commit column below
    # or read one file out of it without a checkout:
    git show <commit>:<path>

The dates are each branch's last commit, not the date it was archived.

The table covers every branch on the remote except `main` and the anchor
itself, so the three refs that postdate the original count are in it too: the
branch this consolidation was assembled on, a throwaway left over from
measuring which ref namespaces the push credentials accept (they take
`refs/heads/*` and refuse deletions, tags and every other namespace, which is
why the anchor is a branch), and `integrate/run48`, the first branch
squash-merged after the anchor was built and the shape every later one will
have: its commits are not in `main`'s history, but merging it into `main` would
change nothing and GitHub keeps its originals at `refs/pull/<n>/head`.
`tool/prune_branches.sh` recognises all of them.

The commit column is the history as it stands after the repository was rewritten
on 2026-09-21, which renumbered every commit in it. Branch names and contents
came through unchanged, and the anchor was rewritten with everything else, so it
still holds all 121 tips. A clone taken before that rewrite carries the old
numbers and will not match this table.

| branch | commit | last commit | disposition |
|---|---|---|---|
| `asam/youthful-curie-6ic7v5` | see `main` | 2026-09-21 | the branch this consolidation was assembled on; its commits reach main through pull requests 54 and 56, so no tip is pinned here |
| `client/board-geometry` | `a53b7b9` | 2026-08-28 | already in main |
| `client/board-tests` | `8b227f7` | 2026-08-28 | already in main |
| `client/board-widget` | `4f85646` | 2026-08-28 | already in main |
| `client/release-signing` | `b3e3ff1` | 2026-08-28 | already in main |
| `client/room-connection` | `fb9df7b` | 2026-08-29 | already in main |
| `client/screenshot-lag` | `32e62ad` | 2026-08-28 | already in main |
| `client/shell` | `5f9fefa` | 2026-08-28 | already in main |
| `client/wire-codec` | `31830eb` | 2026-08-29 | already in main |
| `client/wire-codec-tests` | `ddd04ba` | 2026-08-29 | already in main |
| `client/ws-transport` | `4d42615` | 2026-08-29 | already in main |
| `cursor/home-ui-felt-die-9a17` | `61f0219` | 2026-09-10 | already in main |
| `cursor/setup-cloud-agent-environment-edc6` | `494dac5` | 2026-09-10 | merged into main on 2026-09-21, pull request 38 |
| `fix/static-gate-format` | `2d010d4` | 2026-09-05 | already in main |
| `integrate/board` | `fd6d056` | 2026-08-28 | already in main |
| `integrate/client-codec` | `cf6316e` | 2026-08-29 | already in main, by content |
| `integrate/client-connection` | `d7670e6` | 2026-08-29 | already in main, by content |
| `integrate/no-such-room` | `99bfee6` | 2026-08-28 | already in main |
| `integrate/privacy` | `f2456f8` | 2026-08-28 | already in main |
| `integrate/room-presentation` | `e1424f1` | 2026-08-28 | already in main |
| `integrate/room-screen` | `c647a77` | 2026-08-28 | already in main |
| `integrate/run19` | `effd276` | 2026-08-28 | already in main |
| `integrate/run20` | `dd7ef17` | 2026-08-28 | already in main |
| `integrate/run21` | `c4a9d62` | 2026-08-29 | already in main |
| `integrate/run22` | `dfc0f4e` | 2026-08-29 | already in main |
| `integrate/run23` | `c45f7df` | 2026-08-29 | already in main |
| `integrate/run24` | `555e868` | 2026-08-29 | already in main |
| `integrate/run25` | `74dd6e6` | 2026-08-29 | already in main |
| `integrate/run26` | `4c3f3e0` | 2026-08-29 | already in main |
| `integrate/run27` | `e4b2f2a` | 2026-08-29 | already in main |
| `integrate/run28` | `d4f2b9f` | 2026-08-30 | already in main |
| `integrate/run29` | `7bdd8f7` | 2026-08-31 | already in main |
| `integrate/run30` | `cb8b09b` | 2026-08-31 | already in main |
| `integrate/run31` | `142d9eb` | 2026-09-01 | already in main |
| `integrate/run32` | `b8d46a6` | 2026-09-01 | already in main |
| `integrate/run33` | `0d6c67e` | 2026-09-02 | already in main |
| `integrate/run34` | `6939146` | 2026-09-03 | already in main |
| `integrate/run39` | `bc86343` | 2026-09-07 | already in main |
| `integrate/run44` | `f906c88` | 2026-09-14 | already in main, by content |
| `integrate/run44-client2` | `cebd451` | 2026-09-14 | landed squashed as pull request 43 |
| `integrate/run45-139` | `813be6d` | 2026-09-15 | landed squashed as pull request 44 |
| `integrate/run46` | `d6dc9f1` | 2026-09-15 | already in main, by content |
| `integrate/run47` | `5ae7cb8` | 2026-09-16 | landed squashed as pull request 48 |
| `integrate/run48` | `6567fc8` | 2026-09-21 | landed squashed as pull request 55 |
| `integrate/turn-loop` | `d754ebb` | 2026-08-28 | already in main |
| `ops/app-links` | `af9df92` | 2026-08-29 | already in main |
| `ops/compose-environment` | `2f86818` | 2026-08-28 | already in main |
| `ops/deploy-per-environment` | `37d6d31` | 2026-08-28 | already in main |
| `ops/screenshot-join` | `db4341d` | 2026-08-28 | already in main |
| `ops/screenshot-nav` | `135ee30` | 2026-08-28 | already in main |
| `ops/store-graphics` | `051632f` | 2026-08-28 | already in main |
| `ops/store-graphics-r3` | `c566add` | 2026-08-28 | replaced by the die artwork, ops/store-graphics-v2, pull request 28 |
| `order/116-reconnect-stall` | `5f393a3` | 2026-09-04 | diagnostics for a stall the resume watchdog closed in run 39; never opened as a pull request |
| `order/120-turn-timer-proof` | `c809bc2` | 2026-09-06 | already in main |
| `order/128-store-screenshots` | `43454df` | 2026-09-08 | landed squashed as pull request 32 |
| `order/129-app-icon` | `da2de85` | 2026-09-08 | already in main, by content |
| `order/130-wt` | `c9d166e` | 2026-09-08 | pull request 35 closed unmerged; replaced by order 133, pull request 39 |
| `order/131-wt` | `4024894` | 2026-09-08 | already in main, by content |
| `order/132a-wt` | `686a747` | 2026-09-08 | landed squashed as pull request 33 |
| `order/132b-wt` | `e5fc125` | 2026-09-08 | landed squashed as pull request 36; the proof it added has since been rewritten on main |
| `order/133-wt` | `24f1d3a` | 2026-09-13 | already in main, by content |
| `order/134-wt` | `83d59d2` | 2026-09-14 | already in main |
| `order/135-wt` | `c1431d7` | 2026-09-14 | landed squashed as pull request 41 |
| `order/136-wt` | `70f962e` | 2026-09-14 | landed squashed as pull request 41 |
| `order/137-wt` | `8578fc8` | 2026-09-14 | landed squashed as pull request 43 |
| `order/138-wt` | `16db70a` | 2026-09-14 | landed squashed as pull request 43 |
| `order/139-wt` | `483597b` | 2026-09-14 | landed squashed as pull request 44 |
| `order/140-wt` | `21bca99` | 2026-09-14 | already in main, by content |
| `order/141-wt` | `4bc06d0` | 2026-09-14 | landed squashed as pull request 44 |
| `order/142-wt` | `17a0011` | 2026-09-15 | already in main, by content |
| `order/143-wt` | `618c833` | 2026-09-15 | landed squashed as pull request 46 |
| `order/147-wt` | `be87072` | 2026-09-15 | landed squashed as pull request 48 |
| `order/151-wt` | `32e695b` | 2026-09-16 | already in main, by content |
| `order/turn-timer-expiry` | `1db2dc1` | 2026-09-05 | already in main |
| `probe-branch-test` | `c4a93fe` | 2026-09-17 | throwaway from measuring which ref namespaces the push credentials accept |
| `server/container-deploy` | `d00eeff` | 2026-08-27 | already in main |
| `server/dice-steering` | `1d37ef5` | 2026-08-28 | already in main |
| `server/fairness-lobby` | `ae3162c` | 2026-08-28 | already in main |
| `server/fairness-tests` | `373c370` | 2026-08-28 | already in main |
| `server/fairness-tests-r2` | `03972f9` | 2026-08-28 | already in main |
| `server/room-registry` | `1ba7e64` | 2026-08-23 | already in main |
| `server/set-seed-no-such-room` | `03dfa9d` | 2026-08-28 | already in main |
| `server/simulator` | `f1c97fc` | 2026-08-28 | already in main |
| `server/turn-after-start-r2` | `dd7ef17` | 2026-08-28 | already in main |
| `server/turn-after-start-tests` | `d2f6f3b` | 2026-08-28 | already in main |
| `server/turn-loop` | `c94826f` | 2026-08-28 | already in main |
| `server/turn-loop-tests` | `32056d3` | 2026-08-28 | already in main |
| `server/wire-layer` | `de80558` | 2026-08-28 | already in main |
| `spec/turn-after-start` | `8835dc3` | 2026-08-28 | already in main |
| `spine/face-engine` | `4e94fb8` | 2026-08-28 | already in main |
| `spine/face-in-intention` | `7e42b92` | 2026-08-28 | already in main |
| `spine/face-tests` | `4231432` | 2026-08-28 | already in main |
| `spine/fair-dice` | `6c2528c` | 2026-08-28 | already in main |
| `spine/specs-and-verifier` | `043ca5d` | 2026-08-24 | already in main |
| `spine/workspace` | `4aa5e9a` | 2026-08-20 | already in main |
| `test/app-links` | `dfa8348` | 2026-08-29 | already in main |
| `test/dice-oracle-window` | `01a2d26` | 2026-08-28 | already in main |
| `test/room-connection` | `f62f179` | 2026-08-29 | already in main |
| `test/snapshot-rulings` | `958be15` | 2026-08-29 | already in main |
| `ux/A-c1` | `a5364a9` | 2026-09-16 | already in main |
| `ux/B-c1` | `f1a7db7` | 2026-09-17 | already in main |
| `ux/C-c1` | `a65af26` | 2026-09-18 | merged into main on 2026-09-21, inside ux/D-c1 |
| `ux/D-c1` | `6288fea` | 2026-09-18 | merged into main on 2026-09-21 |
| `ux/program` | `7b0b5e6` | 2026-09-18 | merged into main on 2026-09-21, inside ux/D-c1 |
| `ux/spike-A-c1-board-lobby` | `6449875` | 2026-09-16 | spike; PROGRAM.md says a spike is never merged |
| `ux/spike-A-c1-die-create` | `8e181a7` | 2026-09-16 | spike; PROGRAM.md says a spike is never merged |
| `ux/spike-A-c1-swipe-leave` | `09dc4ac` | 2026-09-16 | spike; PROGRAM.md says a spike is never merged |
| `ux/spike-B-c1-hand-scheme` | `c07a1ad` | 2026-09-17 | spike; PROGRAM.md says a spike is never merged |
| `ux/spike-B-c1-neon-underfelt` | `a40e75b` | 2026-09-17 | spike; PROGRAM.md says a spike is never merged |
| `ux/spike-C-c1-forced-chain` | `01e69c3` | 2026-09-17 | spike; PROGRAM.md says a spike is never merged |
| `work/093` | `05edd4f` | 2026-08-29 | landed in run 29 and evolved since |
| `work/097` | `a60e7a4` | 2026-08-30 | landed in run 29 and evolved since |
| `work/106` | `49f8201` | 2026-09-01 | already in main |
| `work/106b` | `c9562fc` | 2026-09-01 | already in main |
| `wt/079` | `9a4ca05` | 2026-08-29 | already in main |
| `wt/080` | `a46d7c5` | 2026-08-29 | already in main |
| `wt/081` | `8846e0f` | 2026-08-29 | already in main |
| `wt/081b` | `3a95d79` | 2026-08-29 | already in main |
| `wt/083` | `dc849fb` | 2026-08-29 | already in main |
| `wt/084` | `e0d6111` | 2026-08-29 | already in main |
| `wt/085` | `a83afc8` | 2026-08-29 | already in main |
| `wt/086` | `630a06e` | 2026-08-29 | already in main |
| `wt/087` | `3905031` | 2026-08-29 | already in main |
| `wt/applinks-merge` | `39e1521` | 2026-08-29 | already in main, by content |
| `wt/blind2581` | `a2b6e13` | 2026-08-29 | already in main, by content |
