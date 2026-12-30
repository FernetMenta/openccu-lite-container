# Baseline of the 3.0.2 image (before the Debian userland rebuild)

Date: 2026-12-28. Source: the release root filesystem of openccu-lite 3.0.2 (`build/rootfs-{amd64,arm64}-3.0.2.tar`, kept as `build/baseline/`) and the image built from it (`localhost/occ-baseline:{amd64,arm64}`, the old `localhost/openccu-lite-container:3.0.2-<arch>`). Written by Task 17 step 17.1; the later steps compare against these values (the jar and Java hashes are in `versions.env`, `tests/www-manifest.txt` is the `/www` manifest).

The files below were read with `tar -x` from the two rootfs tars into a scratch directory; amd64 and arm64 were compared and are equal where only one value is given.

## Jars (identical in both architectures, and in Base tag 3.89.16 per `userland-rebuild.md` section 4)

```
383ca17acba23c507c5f55b0a1a9f019398ebfb7df21ada8da8fba0cf467784a  opt/HMServer/HMIPServer.jar
a9db08b580a416b2c805e453842f8134d56c9db014f3eb7ceef83afd4e1d9b94  opt/HMServer/HMServer.jar
ac95ad5ff84c00c7a0613a614cf11ff34b49a7bf046d13ccdf98b4afccd33073  opt/HMServer/coupling/ESHBridge.jar
b46adc2f40e7a06c3798052fb0a70f7cb0cf5e4633510c465618545be2e9b03f  opt/HmIP/hmip-copro-update.jar
```

## Zulu tree (`opt/java-azul`, 21.0.13.1, as shipped in the release rootfs)

Tree hash = `find opt/java-azul -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum`.

| Arch | Files | Tree hash |
| --- | --- | --- |
| amd64 | 109 | `9c462e7a8328e108ab1295e560dce7a1a06721c63c1dbbf55b648469900855c6` |
| arm64 | 108 | `c8708476bd8dfb8a5e2ace5207dfa01814116b9853e32714fb079231979526e5` |

The release tree is a pruned and stripped copy (no `release` file, 108 or 109 files against 112 in the tarball). Cross-check against the Azul tarballs named in `versions.env` (sha256 from `api.azul.com/metadata/v1/zulu/packages/<uuid>`, downloaded and verified, 2026-12-28): every non-ELF file of the release tree is byte-identical to the tarball file; 64 files per architecture are identical, the 45 (x64) and 44 (aarch64) that differ are all ELF files (stripped by the release build, for example `bin/java` 13320 bytes against 13104 bytes). So the release ships the same Zulu 21.0.13.1 build; the checksums in `versions.env` are the ones of the unmodified tarballs.

Per-file sha256 of the amd64 tree:

```
d83d865ecf5cdbc8fe11c279a7f00876027f0f1eb8b521c76075480496db4ffb  opt/java-azul/DISCLAIMER
7f0f151ca6c272c1186bd91e6e0ffbadbb87970744b76debe5ce08be3da2a6ad  opt/java-azul/bin/java
3be1932097dbaac20af0cf7b37a4d3f6b3178737482d4b194355ee2a2211f60c  opt/java-azul/bin/jfr
fd8ba50db614f196888ab8f97e1f843809db095c8899aed37943e9623e08cc71  opt/java-azul/bin/jrunscript
950777ca63cf28576244d6a33be928933876c4d8b0a6f06f10b067c97b1b3cf0  opt/java-azul/bin/jwebserver
8e5e39254ff2d62405152f74e1aa82eb73248e186ceb6cdb5cd515f8566a088c  opt/java-azul/bin/keytool
7525fc0706e3752eb250b82f20003076fe597eb80ae60e47802f4d93ab4e5e6d  opt/java-azul/bin/rmiregistry
7d95c49465d0c836d608d02856d3b097934dfb5dc4bd2279affaf337d045b708  opt/java-azul/conf/jaxp.properties
b62d2733ab99556b108a1951d894c5a8d76b1ac7a00c02c388f9eb9be046c56f  opt/java-azul/conf/logging.properties
0c25d26ee212ca1e8c33f67c3c460d43fe849c3a1d23dbe341148517602b280c  opt/java-azul/conf/management/jmxremote.access
0273b6a6b9e20e6ce54c5aee70164028e0395063b2b7d39060a40b6495543dbf  opt/java-azul/conf/management/jmxremote.password.template
07dffdd85b01c19bf46ca320a699aba48dd6b01043eb0bd6a9528c7993312bad  opt/java-azul/conf/management/management.properties
2e070ed1d97052f0ce8771ed2ef74a38d7c260a45fde7a3682c8844e5fdf58a4  opt/java-azul/conf/net.properties
e9441e51f0d29e25313d33a9005640f11ad93c27f01bc46a34bf02f2a98ffd6b  opt/java-azul/conf/sdp/sdp.conf.template
d51bcab7ed301caeff3779a5e777e6019864cecee5e2abc102ef991b0de77af2  opt/java-azul/conf/security/java.policy
765deb3063e08c65adf15516df1282dc09f5c8531a92b6ccfc7f008a4adafbd1  opt/java-azul/conf/security/java.security
6da0747334b0fea7592fd92614b2bbc8b126535e129b1fee483774d914e98eb5  opt/java-azul/conf/security/policy/README.txt
758b930a526fc670ab7537f8c26321527050a31f5f42149a2dda623c56a0a1a9  opt/java-azul/conf/security/policy/limited/default_US_export.policy
2b2627548e61316150d47ffc3e6cad465ca05b3cccd4785eb7d21aa7baa0f441  opt/java-azul/conf/security/policy/limited/default_local.policy
8c3d7648abcd95a272ce12db870082937f4d7f6878d730d83cb7fbb31eb8b2c9  opt/java-azul/conf/security/policy/limited/exempt_local.policy
758b930a526fc670ab7537f8c26321527050a31f5f42149a2dda623c56a0a1a9  opt/java-azul/conf/security/policy/unlimited/default_US_export.policy
8d8a318e6d90dfd7e26612d2b6385aa704f686ca6134c551f8928418d92b851a  opt/java-azul/conf/security/policy/unlimited/default_local.policy
299c2360b6155eb28990ec49cd21753f97e43442fe8fab03e04f3e213df43a66  opt/java-azul/conf/sound.properties
a69bce275ba7a3570af6579cb0f55682cd75fedfcd49e0e8e9022270c447c916  opt/java-azul/legal/java.base/ADDITIONAL_LICENSE_INFO
75292f03bf23d3db7c985aecc191029b93883200721ed23ed34a2e601463df33  opt/java-azul/legal/java.base/ASSEMBLY_EXCEPTION
4b9abebc4338048a7c2dc184e9f800deb349366bdf28eb23c2677a77b4c87726  opt/java-azul/legal/java.base/LICENSE
45c6d4da48325edfbff3dcf71c704e504c057904435ed23c6d57046d551eb69d  opt/java-azul/legal/java.base/aes.md
683be15695bd248272d60f5b7fbe5e126a935ea6bf231a624a9aa164733e1d1d  opt/java-azul/legal/java.base/asm.md
bef40679922d6fdfb7e4ddb223ad6722300f6054ba737bbf6188d60fcec517f9  opt/java-azul/legal/java.base/c-libutl.md
19515e14a240e022640e95b61b5095127fa9690755950b4a2b0a02e783e08163  opt/java-azul/legal/java.base/cldr.md
589e34f142cdf7d1430daa573e61c2e3dd0330c9eb5a2c00d4a98b3a4450810b  opt/java-azul/legal/java.base/gcc.md
1bf28459c6e0af9f3429f4f8becd1668d6544055f8df240277456bc4b3d8a752  opt/java-azul/legal/java.base/icu.md
861de1e4992a7d28f1de25c73cd50d26a94779ebd749c0643fecfa56442c3429  opt/java-azul/legal/java.base/public_suffix.md
5a792b5a74ad2a5f3d6a7ad8b7a841116e58a772c18bc6e392320a365b222c76  opt/java-azul/legal/java.base/siphash.md
6f72f10d166b2c2e8a395e03e734c5afc852b59aeca73ced124f6b9c96268d53  opt/java-azul/legal/java.base/unicode.md
077721cd53acf8b2c50701fcc9c319bbbf6dfc779434877f0fa4652040705534  opt/java-azul/legal/java.desktop/colorimaging.md
2bd2fcac6bc28990b35561035f9e664589bc8be7ebb8a6b17739f48540d0f1eb  opt/java-azul/legal/java.desktop/freetype.md
206aab89ec75968e48a6a1ed6df7d8b9bfb7aea12cbe4c9345d93e5d97460a25  opt/java-azul/legal/java.desktop/giflib.md
5ec7cba7f8e7fc3a089213140aab6fa1b3bd5bf8a91bf8bddb3b8d315fc5f7d0  opt/java-azul/legal/java.desktop/harfbuzz.md
c1dfb9719a71ad9f861f8728550542d681e25c8ef40e6393606e6e2a0c1d653a  opt/java-azul/legal/java.desktop/jpeg.md
843f9f6fa9c3f8109fcf4d5fe74caf7f2ae8e9bcd92238e4aff2d428c932b24b  opt/java-azul/legal/java.desktop/lcms.md
7cfe7b6d6e6f73deec9c2e5f3a935b29b459c65f3c291359a71cce2313f3d132  opt/java-azul/legal/java.desktop/libpng.md
63f4e6f75caebbccb95d903fb43e46ac7111b3624d0a34f146b276d7d9e7b152  opt/java-azul/legal/java.desktop/mesa3d.md
56a8fb1652c70ac204d13bb52ca4d678162e7d21a97d10209c2a633de8082de0  opt/java-azul/legal/java.desktop/pipewire.md
1d4ffa93c87f35084b02a7aa90a21084b4019db4fe1003c2e5ce775b4a384f59  opt/java-azul/legal/java.desktop/xwd.md
b39ce363c281ed36e937f9e6c03311d7dbf0b20d3614dde084130c2a10909692  opt/java-azul/legal/java.smartcardio/pcsclite.md
d08690d25f660f145c73365d260ed522cd0aace8a0e1396706551b7a1ae8c9a3  opt/java-azul/legal/java.xml.crypto/santuario.md
cd578186ad93de46cca29ec8ace2b11f9da751987f3f140e6095c528596cc8c1  opt/java-azul/legal/java.xml/bcel.md
6686e8877667584a3a7c07344baadca1a03e29f677162d87c3c0811e990d1148  opt/java-azul/legal/java.xml/dom.md
8d5dcfdf50455a3c34c753a98f21e953248af200415a9084e3f102cb6c43b8bf  opt/java-azul/legal/java.xml/jcup.md
c27eb875da4be683d4d7422be986e5e30f636ede31958ff1d39f9cd6109e7a00  opt/java-azul/legal/java.xml/xalan.md
4a6bf6b367193ee68681cb2d9fed30ffc5d62dd2d477bd62e0271707d71b3244  opt/java-azul/legal/java.xml/xerces.md
1f36ff1342a581142c858f90064e20633d43529ac82adb85345bd902a14e18b2  opt/java-azul/legal/jdk.crypto.cryptoki/pkcs11cryptotoken.md
371974b1fca3744a3892c7ee1fcc593b8b4281fc218f4cafd2f709e9df5fd81d  opt/java-azul/legal/jdk.crypto.cryptoki/pkcs11wrapper.md
17312591cabee3ef6c34ed8897d92e4e361ba9cea41ec00dcd61a322a8fc2cdb  opt/java-azul/legal/jdk.dynalink/dynalink.md
c326144a2351c9608fa708b5d7d3c5a3da03e82b66479b128e9db4969539824a  opt/java-azul/legal/jdk.localedata/thaidict.md
e5ef97a1545ec5d99da80d2216620b71e0d43022f2333b36242121d05f61b6b1  opt/java-azul/lib/classlist
4a339fcbc3626a43f3422a2dbea2bf072914e1a37c757b7fd4b346d919d25dad  opt/java-azul/lib/jexec
4fed4b508c5f1b69578293df84f94a63752f86b4259d97e12884e3b2ec56ef50  opt/java-azul/lib/jfr/default.jfc
485fb90dbecee9a950c45247464351162b1eb0c35387fbb929f002c600807251  opt/java-azul/lib/jfr/profile.jfc
20b3a936d379427618efdd227ed2f4251b7d4b895cb6e74e48581d2b855c841a  opt/java-azul/lib/jrt-fs.jar
99709b9ed215c72f032ef5e0a38d06dc62d66e6efd003b722fa12a464c814e3c  opt/java-azul/lib/jspawnhelper
aa9efb969444c1484e29adecab55a122458090616e766b2f1230ef05bc3867e0  opt/java-azul/lib/jvm.cfg
af4b66d4d7f2b903da8acd382b1b2debe116b0ede952e466f6e1753f902b1ea0  opt/java-azul/lib/libawt.so
e31cb08398b45a1f0be2137161147557a54e240049adc91cf2db5520200b5e05  opt/java-azul/lib/libawt_headless.so
d1aea47f5ddef639cf5fce2d58e593501d9208d347bf1b4d171c1444bb00ed5a  opt/java-azul/lib/libawt_xawt.so
bba185fcf4855429027c4991372b5735802d9003cb0ce54502aa04c3f65d809d  opt/java-azul/lib/libdt_socket.so
5031a42cb7973d74ff6b9669a1d8cc1108346240509a3e33cb231ab87018acf0  opt/java-azul/lib/libextnet.so
5446c22f979c410d1f3a8ddd33eebbcfd2897ea56a63ffc13cbab5f81fc8336e  opt/java-azul/lib/libfontmanager.so
efbe986e5e889b9ad2bb04b8e43d5a5556baa51727e8cbb43158df51520f8975  opt/java-azul/lib/libfreetype.so
1435d2fb0da4fa5064314d0cdab400bf9e1ed08c0ccf10ac23981cc0baf06a3a  opt/java-azul/lib/libinstrument.so
4f41a1209053323cf242fcf3c1e0f9a57d5be98e4d0351972cc3adb297df47ed  opt/java-azul/lib/libj2gss.so
21df2da4eebda7889a4f83a325833081c8d2b5ea06586d615ff1b062704bb884  opt/java-azul/lib/libj2pcsc.so
66e18e3cf6783d1af0a397778d32ac24650671cab47334c60b3d857349e0826e  opt/java-azul/lib/libj2pkcs11.so
db81df5ab7a26e576681d95dbbc2f62b770ee17d57d9e709c67e30d081c76655  opt/java-azul/lib/libjaas.so
0272b19e864dac241b26a004c8cb2dd0f5f8b92fdfc7bb0b10eb6e31f657ce67  opt/java-azul/lib/libjava.so
94f551f26606cf41ae53f6ff902116769ac9e16385d01b1e09bc47b29870157d  opt/java-azul/lib/libjavajpeg.so
c9793d73918f2b6b80b5ed2d249d866f25b497397ba5c654015ae56ded5ca67e  opt/java-azul/lib/libjawt.so
a263a7718aac3d3b84ddce3539a2db8e7598b33f5107541ba00c1d417effddaa  opt/java-azul/lib/libjdwp.so
d01dd11a8d095a865ccfe34b1566ef8ee3b34c2fcadf028374009fdff73a21f5  opt/java-azul/lib/libjimage.so
40e18e2181f0923981d25b166426d8735a81d33f9b1479b110356e9e0528c156  opt/java-azul/lib/libjli.so
533423609d8cbaa4347113eaa06e05a7152cab1d1caff889ae21a2387ce54771  opt/java-azul/lib/libjsig.so
8e23674e01874d8ee9c9ee8fec98d2d111d329609654970dcc8041e5bda3f537  opt/java-azul/lib/libjsound.so
33b94845343f1c5e8f1def21bac473d6e81de8d0e83f2691ec2ce8e7d3c60a85  opt/java-azul/lib/libjsvml.so
a92f13d3e60041afd8ec17b6cfa8d3c60357d6d090b7eb49a0cffdc5616773ae  opt/java-azul/lib/liblcms.so
44a1852da4bd5752a7041bda46024a9104e93ff46de1eb4dbdd5c4092a1c635c  opt/java-azul/lib/libmanagement.so
5a61f2e7162a86079c4d9e3a9d47ccfe92a7cec9e1257f8a7bc7a946b436782d  opt/java-azul/lib/libmanagement_agent.so
c6c0922d6fb0b843630ce6c8470109b7050fd6036d9c187f74bedacda1846225  opt/java-azul/lib/libmanagement_ext.so
a9c6178b7bc1fa7d80a849774ba585d913fac65b7792dd7b69bcf07817c2a38a  opt/java-azul/lib/libmlib_image.so
df4d29e588e2b9e4299e3889c2d695075d396637cdff639070634bc26f07c010  opt/java-azul/lib/libnet.so
2d697cb97a20a048d53e3a17253c718fe85d3e9ccfd5a2be6201861bd6053274  opt/java-azul/lib/libnio.so
7c5cf6f448ae90959431bcb789871f5c079865d992dabe6f43427e3ac9d076e1  opt/java-azul/lib/libprefs.so
6e326c7ab910f2140d9a4e4d46877fb5fadc8c995a05cedf0af2ff954691e833  opt/java-azul/lib/librmi.so
b8c3bcebb4ff404e590cc326706689fd7bd9f774df9ac73fef608126349ae8f2  opt/java-azul/lib/libsctp.so
87a54bd05204bf8e8424e7a184df805da52539d42f522b230bf767f694ec3234  opt/java-azul/lib/libsplashscreen.so
d0e63169480e5a46115b37131d7d2395119cb08afc4f138e7bf61a1f0ab8902e  opt/java-azul/lib/libsyslookup.so
a18aa35962b9c1387115d5a4ee56479ba474946326fda3684488de50d91e78e6  opt/java-azul/lib/libverify.so
815018711d567731aad10f1ee320d106af1d311863c4d2c3db91eeb4c29cdb0d  opt/java-azul/lib/libzip.so
f20797d924af0deb8b586c7eb24fe13a0028ec03521593bcfbc790fc8b0b4566  opt/java-azul/lib/modules
5a4bd51b969bf187ff86d94f4a71fdfbfa602762975fa3c73d264b4575f7c78f  opt/java-azul/lib/psfont.properties.ja
780c565d5af3ee6f68b887b75c041cdf46a0592f67012f12eeb691283e92630a  opt/java-azul/lib/psfontj2d.properties
2596bb6dda83c66d96c5a252d7b2ae1f24cc1ae3f1890223b4f3591a8d52bf10  opt/java-azul/lib/security/blocked.certs
c4ea628ed2497ee7973dc642c362d233e50a6f9d45574bb5a2c619628721d534  opt/java-azul/lib/security/cacerts
e8df781dfdd6d3947ec50d8e14535cb6e30fe41c11576e5be9953e50888d0afb  opt/java-azul/lib/security/default.policy
16b42002aa6f83a7763c4cdbd399ecf738460377d447e362884495545afd60a3  opt/java-azul/lib/security/public_suffix_list.dat
e89b0be5c77b944778c7eeb5701a6a3cee3d7fc0197bcbae9fc141812f146414  opt/java-azul/lib/server/classes.jsa
54bc85e6959e4ccea0c4530246593bfb56fd3b843759e850acd185944a15f5f6  opt/java-azul/lib/server/libjsig.so
c8c075257cd68f3987736565d151e8bcb42ebf7aef2a88e778a73537bfd4a64f  opt/java-azul/lib/server/libjvm.so
d520bcca7a8fc01b48cb040b5b0d605e0236750baad303459c94a8345ad987de  opt/java-azul/lib/tzdb.dat
```

Per-file sha256 of the arm64 tree:

```
d83d865ecf5cdbc8fe11c279a7f00876027f0f1eb8b521c76075480496db4ffb  opt/java-azul/DISCLAIMER
fcc896b4453cc310b7e0a19bd9353d4b9649ed3a8e46b507f6e8d07e8ccbb3df  opt/java-azul/bin/java
0f5732569713092fbff310626de684cef9fe12d8829fef26ba72e85749cb4e6e  opt/java-azul/bin/jfr
e9bcb0848ad3262ccf8aefb6736b494a99e95a73e74b6aee7c9447a37a6f8e6b  opt/java-azul/bin/jrunscript
d4af341e2287f89c0463d3655319e9e3e97a14a3b8ba38f628cc092da4710405  opt/java-azul/bin/jwebserver
862276e9e498ac2362961a20a8686d38ccb828caaf4aa2331f4ef1401c6dfd3c  opt/java-azul/bin/keytool
50a5e01e8b1ae8918729647c2614dc572756c60349b2037eecd80f90cbb11025  opt/java-azul/bin/rmiregistry
7d95c49465d0c836d608d02856d3b097934dfb5dc4bd2279affaf337d045b708  opt/java-azul/conf/jaxp.properties
b62d2733ab99556b108a1951d894c5a8d76b1ac7a00c02c388f9eb9be046c56f  opt/java-azul/conf/logging.properties
0c25d26ee212ca1e8c33f67c3c460d43fe849c3a1d23dbe341148517602b280c  opt/java-azul/conf/management/jmxremote.access
0273b6a6b9e20e6ce54c5aee70164028e0395063b2b7d39060a40b6495543dbf  opt/java-azul/conf/management/jmxremote.password.template
07dffdd85b01c19bf46ca320a699aba48dd6b01043eb0bd6a9528c7993312bad  opt/java-azul/conf/management/management.properties
2e070ed1d97052f0ce8771ed2ef74a38d7c260a45fde7a3682c8844e5fdf58a4  opt/java-azul/conf/net.properties
e9441e51f0d29e25313d33a9005640f11ad93c27f01bc46a34bf02f2a98ffd6b  opt/java-azul/conf/sdp/sdp.conf.template
d51bcab7ed301caeff3779a5e777e6019864cecee5e2abc102ef991b0de77af2  opt/java-azul/conf/security/java.policy
765deb3063e08c65adf15516df1282dc09f5c8531a92b6ccfc7f008a4adafbd1  opt/java-azul/conf/security/java.security
6da0747334b0fea7592fd92614b2bbc8b126535e129b1fee483774d914e98eb5  opt/java-azul/conf/security/policy/README.txt
758b930a526fc670ab7537f8c26321527050a31f5f42149a2dda623c56a0a1a9  opt/java-azul/conf/security/policy/limited/default_US_export.policy
2b2627548e61316150d47ffc3e6cad465ca05b3cccd4785eb7d21aa7baa0f441  opt/java-azul/conf/security/policy/limited/default_local.policy
8c3d7648abcd95a272ce12db870082937f4d7f6878d730d83cb7fbb31eb8b2c9  opt/java-azul/conf/security/policy/limited/exempt_local.policy
758b930a526fc670ab7537f8c26321527050a31f5f42149a2dda623c56a0a1a9  opt/java-azul/conf/security/policy/unlimited/default_US_export.policy
8d8a318e6d90dfd7e26612d2b6385aa704f686ca6134c551f8928418d92b851a  opt/java-azul/conf/security/policy/unlimited/default_local.policy
299c2360b6155eb28990ec49cd21753f97e43442fe8fab03e04f3e213df43a66  opt/java-azul/conf/sound.properties
a69bce275ba7a3570af6579cb0f55682cd75fedfcd49e0e8e9022270c447c916  opt/java-azul/legal/java.base/ADDITIONAL_LICENSE_INFO
75292f03bf23d3db7c985aecc191029b93883200721ed23ed34a2e601463df33  opt/java-azul/legal/java.base/ASSEMBLY_EXCEPTION
4b9abebc4338048a7c2dc184e9f800deb349366bdf28eb23c2677a77b4c87726  opt/java-azul/legal/java.base/LICENSE
45c6d4da48325edfbff3dcf71c704e504c057904435ed23c6d57046d551eb69d  opt/java-azul/legal/java.base/aes.md
683be15695bd248272d60f5b7fbe5e126a935ea6bf231a624a9aa164733e1d1d  opt/java-azul/legal/java.base/asm.md
bef40679922d6fdfb7e4ddb223ad6722300f6054ba737bbf6188d60fcec517f9  opt/java-azul/legal/java.base/c-libutl.md
19515e14a240e022640e95b61b5095127fa9690755950b4a2b0a02e783e08163  opt/java-azul/legal/java.base/cldr.md
589e34f142cdf7d1430daa573e61c2e3dd0330c9eb5a2c00d4a98b3a4450810b  opt/java-azul/legal/java.base/gcc.md
1bf28459c6e0af9f3429f4f8becd1668d6544055f8df240277456bc4b3d8a752  opt/java-azul/legal/java.base/icu.md
861de1e4992a7d28f1de25c73cd50d26a94779ebd749c0643fecfa56442c3429  opt/java-azul/legal/java.base/public_suffix.md
5a792b5a74ad2a5f3d6a7ad8b7a841116e58a772c18bc6e392320a365b222c76  opt/java-azul/legal/java.base/siphash.md
6f72f10d166b2c2e8a395e03e734c5afc852b59aeca73ced124f6b9c96268d53  opt/java-azul/legal/java.base/unicode.md
077721cd53acf8b2c50701fcc9c319bbbf6dfc779434877f0fa4652040705534  opt/java-azul/legal/java.desktop/colorimaging.md
2bd2fcac6bc28990b35561035f9e664589bc8be7ebb8a6b17739f48540d0f1eb  opt/java-azul/legal/java.desktop/freetype.md
206aab89ec75968e48a6a1ed6df7d8b9bfb7aea12cbe4c9345d93e5d97460a25  opt/java-azul/legal/java.desktop/giflib.md
5ec7cba7f8e7fc3a089213140aab6fa1b3bd5bf8a91bf8bddb3b8d315fc5f7d0  opt/java-azul/legal/java.desktop/harfbuzz.md
c1dfb9719a71ad9f861f8728550542d681e25c8ef40e6393606e6e2a0c1d653a  opt/java-azul/legal/java.desktop/jpeg.md
843f9f6fa9c3f8109fcf4d5fe74caf7f2ae8e9bcd92238e4aff2d428c932b24b  opt/java-azul/legal/java.desktop/lcms.md
7cfe7b6d6e6f73deec9c2e5f3a935b29b459c65f3c291359a71cce2313f3d132  opt/java-azul/legal/java.desktop/libpng.md
63f4e6f75caebbccb95d903fb43e46ac7111b3624d0a34f146b276d7d9e7b152  opt/java-azul/legal/java.desktop/mesa3d.md
56a8fb1652c70ac204d13bb52ca4d678162e7d21a97d10209c2a633de8082de0  opt/java-azul/legal/java.desktop/pipewire.md
1d4ffa93c87f35084b02a7aa90a21084b4019db4fe1003c2e5ce775b4a384f59  opt/java-azul/legal/java.desktop/xwd.md
b39ce363c281ed36e937f9e6c03311d7dbf0b20d3614dde084130c2a10909692  opt/java-azul/legal/java.smartcardio/pcsclite.md
d08690d25f660f145c73365d260ed522cd0aace8a0e1396706551b7a1ae8c9a3  opt/java-azul/legal/java.xml.crypto/santuario.md
cd578186ad93de46cca29ec8ace2b11f9da751987f3f140e6095c528596cc8c1  opt/java-azul/legal/java.xml/bcel.md
6686e8877667584a3a7c07344baadca1a03e29f677162d87c3c0811e990d1148  opt/java-azul/legal/java.xml/dom.md
8d5dcfdf50455a3c34c753a98f21e953248af200415a9084e3f102cb6c43b8bf  opt/java-azul/legal/java.xml/jcup.md
c27eb875da4be683d4d7422be986e5e30f636ede31958ff1d39f9cd6109e7a00  opt/java-azul/legal/java.xml/xalan.md
4a6bf6b367193ee68681cb2d9fed30ffc5d62dd2d477bd62e0271707d71b3244  opt/java-azul/legal/java.xml/xerces.md
1f36ff1342a581142c858f90064e20633d43529ac82adb85345bd902a14e18b2  opt/java-azul/legal/jdk.crypto.cryptoki/pkcs11cryptotoken.md
371974b1fca3744a3892c7ee1fcc593b8b4281fc218f4cafd2f709e9df5fd81d  opt/java-azul/legal/jdk.crypto.cryptoki/pkcs11wrapper.md
17312591cabee3ef6c34ed8897d92e4e361ba9cea41ec00dcd61a322a8fc2cdb  opt/java-azul/legal/jdk.dynalink/dynalink.md
c326144a2351c9608fa708b5d7d3c5a3da03e82b66479b128e9db4969539824a  opt/java-azul/legal/jdk.localedata/thaidict.md
e5ef97a1545ec5d99da80d2216620b71e0d43022f2333b36242121d05f61b6b1  opt/java-azul/lib/classlist
da796d710a939d5ba8d7d5a0b19852374b0ea698bb95b036187b38046dc6ca57  opt/java-azul/lib/jexec
4fed4b508c5f1b69578293df84f94a63752f86b4259d97e12884e3b2ec56ef50  opt/java-azul/lib/jfr/default.jfc
485fb90dbecee9a950c45247464351162b1eb0c35387fbb929f002c600807251  opt/java-azul/lib/jfr/profile.jfc
f2a4c4d652eaf429ba8ab6e4b1e4c3ef33988839c76d027e0af0eff27df50d2b  opt/java-azul/lib/jrt-fs.jar
b167ff5032e53be9aba56e7c640b94847861b90eb15fd6819ac47e4b842fb8f4  opt/java-azul/lib/jspawnhelper
aa9efb969444c1484e29adecab55a122458090616e766b2f1230ef05bc3867e0  opt/java-azul/lib/jvm.cfg
dc210caf7fb88aea0aa33a9ca96cf693e7e00cc1e6efc4e94fd2f6e84265b9e6  opt/java-azul/lib/libawt.so
8a060c2d111a252b7c47651795ea51db26114137ccd800614e8dc505e48873a6  opt/java-azul/lib/libawt_headless.so
35028df5ca8637ec488e05ffba366366a1b820f2a1020deb753b972ae48cda1a  opt/java-azul/lib/libawt_xawt.so
b3c022a6c43aecb96dd8dd455cea8c1379530e9be5fa046f2eac717d6e037658  opt/java-azul/lib/libdt_socket.so
809ef9ddf18711044ddd657f34da40921fc6437dec3d5373a72842d720a03fcf  opt/java-azul/lib/libextnet.so
deaa602dd26f01d32f8906c3a00f11dea36bdd497e54accceca1465113138bfe  opt/java-azul/lib/libfontmanager.so
c3b3647492fe07a49f678d55908e6824ee0a1b4ffb6cfeffcf33aa14ac6ad38f  opt/java-azul/lib/libfreetype.so
a31f0dc2802ec823a5e75500fc4b9c34c195a9d9c8f96c01978ae68c20deadd4  opt/java-azul/lib/libinstrument.so
6ed8a42954297b99bebc1a8dbcb34167de2157edd4af02f9a7867c64c8ca337d  opt/java-azul/lib/libj2gss.so
08079c09c192036c4337c5fabe35cfdd0615307d1b8ca4200b1d840eb2177cf1  opt/java-azul/lib/libj2pcsc.so
c9c7d505569d3cc8cf907b46645851e7d1d1762a8fd9896343b9231b3e5fadf5  opt/java-azul/lib/libj2pkcs11.so
e4b523594b70169c9d0a66550832acfbb06621f61c806743b180817a34e38bfd  opt/java-azul/lib/libjaas.so
1bcfbcfee6ff88ae6e0437a401219b746462810448735975c7a5384b817c8a6f  opt/java-azul/lib/libjava.so
c8e45c1b98ffd40b6ac5af4b2d17e6bd5e0dcd383dc27d98427c34c867a40ac6  opt/java-azul/lib/libjavajpeg.so
523afc44accba2dfcdeba4be509b738b41fa189b3bf9767dc059bea7e7bd34e7  opt/java-azul/lib/libjawt.so
ae405b0067d4d744cf28023ad7ab852a8378c4a3287306d7537a06ab03ce6613  opt/java-azul/lib/libjdwp.so
5d27dc8d738bbe26338482464fee728a735b9ecba8eb3c69bd3251d91cb7c950  opt/java-azul/lib/libjimage.so
f3cc96a596375b2240344807e67fde6724866345ade1e50d5732bceabfc2fe6f  opt/java-azul/lib/libjli.so
45b26f92d08b8465d80b1e3405e1c83d6422b07fea2fbe0f19f7413f58fddd46  opt/java-azul/lib/libjsig.so
e2f3bcb6f24aed3c2adc79cda182780ec13d0239de9d2c1fe30f63def30c1201  opt/java-azul/lib/libjsound.so
3e517c07a036f39cb3156821ed8de2ab80db82272752fc3de37e8ff374f2fb1a  opt/java-azul/lib/liblcms.so
762e9481fc3b1116b11c278480dc87d941d41bfad40cf0512aad073cc81bbdbb  opt/java-azul/lib/libmanagement.so
4bbea7a94cf9270f5ab1636c81d4a956f5a201f0d340235a81d1900886c32dad  opt/java-azul/lib/libmanagement_agent.so
4cd648144f3fb339b83089ca0ed4b0f8e4218c3070cb7152d5ef888a872e1cee  opt/java-azul/lib/libmanagement_ext.so
f87e244006bc4439b97acb43af262ab22bd3f852aae8a881fb0bcdceadf4bb1c  opt/java-azul/lib/libmlib_image.so
24337980478cd90b1442387aeb12094b0e679cade4ba525d34c060a9356f6edf  opt/java-azul/lib/libnet.so
b70dce4542bab0b2e75d45cd9ddd9ff36c175fdd193a2c50f70351d31478efd9  opt/java-azul/lib/libnio.so
729d8ff9f9832498e2ea0246de78bac4ec0b43d1751fd1f8c8a8675b3d14ed80  opt/java-azul/lib/libprefs.so
dc6fe6da46bd1793ecc02f4023ecacb138822334678f43258f34dc85c1888039  opt/java-azul/lib/librmi.so
c77684c2a9d413108fcb5e583637bcb0a40916403182653bd07c74fadc143afb  opt/java-azul/lib/libsctp.so
8488725e98e04bf832cbc9a6469999164bcef6ca432695515e7aef2044eb1575  opt/java-azul/lib/libsplashscreen.so
877d2882deb44a00617d0c7ef801d18c3f94d9eae24311dd8854fde87c3c0f7c  opt/java-azul/lib/libsyslookup.so
c1d5e2d278f507e3b7212a043b5a204eb1ac30957b64a44897ea51aa44cfa1d5  opt/java-azul/lib/libverify.so
8214b93357863358ae6c7afc5031b6e128bc75c9c1ca21ed8bd2a9e449d1ea40  opt/java-azul/lib/libzip.so
9a46b74bfa382443e83e6196f5f8092fb2522e03691ccd9e453d7cef40b26af9  opt/java-azul/lib/modules
5a4bd51b969bf187ff86d94f4a71fdfbfa602762975fa3c73d264b4575f7c78f  opt/java-azul/lib/psfont.properties.ja
780c565d5af3ee6f68b887b75c041cdf46a0592f67012f12eeb691283e92630a  opt/java-azul/lib/psfontj2d.properties
2596bb6dda83c66d96c5a252d7b2ae1f24cc1ae3f1890223b4f3591a8d52bf10  opt/java-azul/lib/security/blocked.certs
c4ea628ed2497ee7973dc642c362d233e50a6f9d45574bb5a2c619628721d534  opt/java-azul/lib/security/cacerts
e8df781dfdd6d3947ec50d8e14535cb6e30fe41c11576e5be9953e50888d0afb  opt/java-azul/lib/security/default.policy
16b42002aa6f83a7763c4cdbd399ecf738460377d447e362884495545afd60a3  opt/java-azul/lib/security/public_suffix_list.dat
bae0b867555cb43dcbf9829365a2e9e9dc78950fdb99e54f7454690f1b71115d  opt/java-azul/lib/server/classes.jsa
4006fe8781cbbd8bfbd83d63cc8fc9b01eaa26ff8fb32e50bd42a6f63f27880c  opt/java-azul/lib/server/libjsig.so
0cf99ea5536b5b6ec1ee482294f51f4015f61cf5d99f3616f64fb5a984367f90  opt/java-azul/lib/server/libjvm.so
d520bcca7a8fc01b48cb040b5b0d605e0236750baad303459c94a8345ad987de  opt/java-azul/lib/tzdb.dat
```

## /VERSION

```
VERSION=3.89.16
PRODUCT=ova
PLATFORM=ova
VARIANT=lite
LITE=3.0.2
```

## /www

616 regular files and one link (`www/addons -> /etc/config/addons/www`), no ELF file; amd64 and arm64 are identical. Manifest (sha256 and path of each file) in `tests/www-manifest.txt`. By extension: 589 png, 24 js, 1 each txt, tcl, html.

## /etc/passwd and /etc/group (release rootfs, both architectures)

```
root:x:0:0:root:/root:/bin/sh
daemon:x:1:1:daemon:/usr/sbin:/bin/false
bin:x:2:2:bin:/bin:/bin/false
sys:x:3:3:sys:/dev:/bin/false
sync:x:4:100:sync:/bin:/bin/sync
mail:x:8:8:mail:/var/spool/mail:/bin/false
www-data:x:33:33:www-data:/var/www:/bin/false
operator:x:37:37:Operator:/var:/bin/false
nobody:x:65534:65534:nobody:/home:/bin/false
occulite:x:8100:8100:openccu-lite system service:/usr/local/etc/occulite:/bin/false
rfd:x:8110:8110:BidCos-RF interface daemon (D-55):/:/bin/false
hmipserver:x:8111:8111:HmIP interface server (D-55):/:/bin/false
multimacd:x:8112:8112:radio module multiplexer (D-55):/:/bin/false
hs485d:x:8113:8113:BidCos-Wired interface daemon (D-55):/:/bin/false
hmlangw:x:8114:8114:LAN gateway mode daemon (D-55):/:/bin/false
chrony:x:100:101:Time daemon:/run/chrony:/bin/false
dbus:x:101:102:DBus messagebus user:/run/dbus:/bin/false
sshd:x:102:103:SSH drop priv user:/var/empty:/bin/false
hssled:x:103:111:hss_led user:/:/bin/false
eq3cfg:x:104:112:eq3configd user:/:/bin/false
ssdp:x:105:113:ssdpd user:/:/bin/false
```

```
root:x:0:
daemon:x:1:
bin:x:2:
sys:x:3:
adm:x:4:
tty:x:5:
disk:x:6:
lp:x:7:
mail:x:8:
kmem:x:9:
wheel:x:10:root
cdrom:x:11:
dialout:x:18:
floppy:x:19:
video:x:28:
audio:x:29:
tape:x:32:
www-data:x:33:
operator:x:37:
utmp:x:43:
plugdev:x:46:
staff:x:50:
lock:x:54:
netdev:x:82:
users:x:100:
nobody:x:65534:
occulite:x:8100:
certs:x:8101:
rfd:x:8110:
hmipserver:x:8111:
multimacd:x:8112:
hs485d:x:8113:
hmlangw:x:8114:
raw-uart:x:990:
eq3loop:x:991:
mmd-bidcos:x:992:
mmd-hmip:x:993:
chrony:x:101:
sshd:x:103:
clock:x:989:
systemd-journal:x:104:
input:x:105:
kvm:x:106:
render:x:107:
sgx:x:108:
hm:x:109:
hssled:x:111:
eq3cfg:x:112:
ssdp:x:113:
dbus:x:102:dbus
status:x:110:hssled
usbstorage:x:8102:occulite
```

The entries with uid or gid 8100 to 8114 are in `image/etc/passwd.add` and `image/etc/group.add` (`occulite`, `rfd`, `hmipserver`, `multimacd`, `hs485d`, `hmlangw`; groups `certs` 8101 and `usbstorage` 8102 with member `occulite`). The other entries (`chrony`, `dbus`, `sshd`, `hssled`, `eq3cfg`, `ssdp`, the system groups) belong to the appliance and are not carried.

## lighttpd directives (`/etc/lighttpd/lighttpd.conf`, `modules.conf`, `conf.d/*.conf` of the release, comments removed; key and number of uses)

The release runs lighttpd 1.4.85. The same files are in both architectures. Step 17.7 checks this list against `lighttpd -tt` of 1.4.79.

```
$HTTP[ 22
$SERVER[ 1
auth.require 1
dir-listing.encoding 1
dir-listing.exclude 1
dir-listing.hide-dotfiles 1
dir-listing.hide-header-file 1
dir-listing.hide-readme-file 1
dir-listing.show-header 1
dir-listing.show-readme 1
index-file.names 1
magnet.attract-raw-url-to 2
magnet.attract-response-start-to 4
mimetype.assign 1
proxy.forwarded 4
proxy.header 1
proxy.server 5
server.document-root 1
server.errorfile-prefix 1
server.errorlog-use-syslog 1
server.event-handler 1
server.feature-flags 1
server.follow-symlink 1
server.http-parseopts 1
server.max-connections 1
server.max-fds 1
server.max-keep-alive-idle 1
server.max-keep-alive-requests 1
server.max-read-idle 1
server.max-request-field-size 1
server.max-request-size 6
server.max-write-idle 1
server.modules 2
server.network-backend 1
server.pid-file 1
server.port 1
server.stat-cache-engine 1
server.stream-request-body 2
server.stream-response-body 1
server.systemd-socket-activation 1
server.tag 1
server.upload-dirs 1
server.upload-temp-file-size 1
setenv.add-response-header 2
setenv.set-response-header 8
ssl.engine 5
ssl.openssl.ssl-conf-cmd 1
ssl.pemfile 1
static-file.exclude-extensions 1
url.access-allow 1
url.access-deny 7
url.redirect 2
url.redirect-code 1
var.cache_dir 1
var.conf_dir 1
var.home_dir 1
var.log_root 1
var.server_root 1
var.socket_dir 1
var.state_dir 1
var.vhosts_dir 1
```

Files in `/etc/lighttpd`: `classic-rpc-notready.lua`, `conf.d`, `lighttpd.conf`, `modules.conf`, `occulite-gate.lua`, `occulite-session-header.lua`, `occulite-starting.html`, `occulite-starting.lua`; `conf.d`: `access.conf`, `access_log.conf`, `debug.conf`, `dirlisting.conf`, `fqdnredirect.conf`, `hsts.conf`, `httpsredirect.conf`, `mime.conf`, `occulited.conf`, `proxy.conf`, `setenv.conf`, `sslsettings.conf`, `webui.conf`, `webui_remoteapi.conf`, `webui_remoteapi_notready.conf`.

## Backup (.sbk) made by the old image

Command: `podman exec <container> /bin/createBackup.sh /tmp/bk/test.sbk` in a container of `localhost/occ-baseline:amd64` started as uid 1000 (read-only root, no capabilities). Outer tar members (all root/root):

```
-rw-r--r-- root/root      2903 2026-12-28 18:06 usr_local.tar.gz
-rw-r--r-- root/root        33 2026-12-28 18:06 signature
-rw-r--r-- root/root       326 2026-12-28 18:06 signature.sha256
-rw-r--r-- root/root         2 2026-12-28 18:06 key_index
-rw-r--r-- root/root        27 2026-12-28 18:06 firmware_version
```

`firmware_version`:

```
VERSION=3.89.16
LITE=3.0.2
```

`key_index` holds `0` and a newline. Members of `usr_local.tar.gz` of that backup (fresh `/data`, no radio):

```
usr/local/
usr/local/hmm/
usr/local/hmm/cache/
usr/local/var/
usr/local/var/lib/
usr/local/var/lib/occulite/
usr/local/var/lib/occulite/measurement-removed.json
usr/local/etc/
usr/local/etc/config/
usr/local/etc/config/InterfacesList.xml
usr/local/etc/config/hs485d/
usr/local/etc/config/rfd.conf
usr/local/etc/config/lighttpd/
usr/local/etc/config/lighttpd/hmm.conf
usr/local/etc/config/rfd/
usr/local/etc/config/crypttool.cfg
usr/local/etc/config/firmware/
usr/local/etc/config/classicRpcPlain
usr/local/etc/occulite/
usr/local/etc/occulite/local-token
usr/local/etc/occulite/users.json
usr/local/etc/occulite/ccu-leftovers-removed.json
usr/local/etc/occulite/addon-abi-checked
usr/local/etc/occulite/firmware-state.json
usr/local/etc/occulite/data/
usr/local/etc/occulite/data/.nobackup
usr/local/etc/occulite/storage-writes.json
usr/local/etc/occulite/backup-key/
usr/local/etc/occulite/backup-key/.nobackup
usr/local/etc/occulite/meta.json
usr/local/etc/occulite/ccu-remnants-removed.json
usr/local/etc/occulite/sessions/
usr/local/etc/occulite/sessions/.nobackup
usr/local/etc/occulite/occulited.json
usr/local/etc/occulite/hmip-local-key/
usr/local/etc/occulite/hmip-local-key/state.json
usr/local/etc/occulite/harden-config-dirs.done
usr/local/sdcard/
usr/local/sdcard/.nobackup
```

## execve list of a smoke run of the old image

Command: `strace -f -qq -s 200 -e trace=execve -o /tmp/baseline-execve.log podman run --user 1000:1000 --read-only --cap-drop=ALL --tmpfs /run:rw,exec --tmpfs /var:rw --tmpfs /tmp --security-opt no-new-privileges -v <vol>:/data -p 127.0.0.1::8080 localhost/occ-baseline:amd64`. ptrace was allowed (Yama `ptrace_scope` 1, children of the traced `podman`), so the processes of the container were traced. Run: 60 s with the default `OPENCCU_RADIO` (no radio, so `hmipserver` waits and Java never starts), then `createBackup.sh` through `podman exec` (not traced). The full log is `/tmp/baseline-execve.log` (3031 lines, not kept in the repository). Program and number of calls after the container's `/init` (the first 60 lines are the Podman runtime):

```
./finish 13
./run 14
./stage 2
.s6-svscan/SIGTERM 1
.s6-svscan/finish 1
/command/eltest 21
/command/emptyenv 12
/command/exec 12
/command/ifelse 12
/command/importas 12
/command/printcontenv 17
/command/s6-cat 7
/command/s6-chmod 1
/command/s6-chown 2
/command/s6-envdir 12
/command/s6-grep 1
/command/s6-linkname 1
/command/s6-linux-init-maker 1
/command/s6-ls 5
/command/s6-mkdir 2
/command/s6-mount 1
/command/s6-overlay-stat 1
/command/s6-overlay-suexec 1
/command/s6-rc 2
/command/s6-rc-compile 1
/command/s6-rc-init 1
/command/s6-rmrf 3
/command/s6-sort 4
/command/s6-svc 1
/command/s6-svscanctl 1
/command/sh 12
/init 1
/package/admin/execline/command/background 1
/package/admin/execline/command/eltest 2
/package/admin/execline/command/exit 1
/package/admin/execline/command/fdclose 2
/package/admin/execline/command/fdmove 2
/package/admin/execline/command/foreground 1
/package/admin/execline/command/ifelse 2
/package/admin/execline/command/multisubstitute 1
/package/admin/execline/command/wait 1
/package/admin/s6-2.15.1.0/command/s6-ftrigrd 12
/package/admin/s6-2.15.1.0/command/s6-ipcclient 10
/package/admin/s6-2.15.1.0/command/s6-sudoc 10
/package/admin/s6-2.15.1.0/command/s6-svc 11
/package/admin/s6-2.15.1.0/command/s6-svlisten 11
/package/admin/s6-linux-init/command/s6-linux-init 1
/package/admin/s6-linux-init/command/s6-linux-init-shutdown 1
/package/admin/s6-linux-init/command/s6-linux-init-shutdownd 2
/package/admin/s6-overlay-3.2.3.2/etc/s6-rc/scripts/cont-finish 1
/package/admin/s6-overlay-3.2.3.2/etc/s6-rc/scripts/cont-init 1
/package/admin/s6-overlay-3.2.3.2/etc/s6-rc/scripts/fix-attrs 1
/package/admin/s6-overlay-3.2.3.2/etc/s6-rc/scripts/services-down 1
/package/admin/s6-overlay-3.2.3.2/etc/s6-rc/scripts/services-up 1
/package/admin/s6-overlay-3.2.3.2/libexec/preinit 1
/package/admin/s6-overlay-3.2.3.2/libexec/stage0 1
/package/admin/s6-rc/command/s6-rc-oneshot-run 10
/package/admin/s6/command/s6-envdir 1
/package/admin/s6/command/s6-ipcserver-access 10
/package/admin/s6/command/s6-ipcserver-socketbinder 1
/package/admin/s6/command/s6-ipcserverd 1
/package/admin/s6/command/s6-sudo 10
/package/admin/s6/command/s6-sudod 10
/package/admin/s6/command/s6-supervise 9
/package/admin/s6/command/s6-svc 12
/package/admin/s6/command/s6-svscan 1
/package/admin/s6/command/s6-svscanctl 1
/run/s6/basedir/bin/init 1
/run/s6/basedir/scripts/rc.init 1
/run/s6/basedir/scripts/rc.shutdown 1
/usr/bin/cat 9
/usr/bin/chmod 12
/usr/bin/cp 1
/usr/bin/curl 15
/usr/bin/dirname 1
/usr/bin/grep 1
/usr/bin/head 3
/usr/bin/hostname 8
/usr/bin/id 1
/usr/bin/ip 1
/usr/bin/jq 15
/usr/bin/ln 2
/usr/bin/mkdir 27
/usr/bin/mv 3
/usr/bin/occulited 53
/usr/bin/podman 1
/usr/bin/rm 7
/usr/bin/sed 5
/usr/bin/sh 12
/usr/bin/sleep 22
/usr/bin/systemctl 8
/usr/bin/tr 4
/usr/bin/uname 7
/usr/libexec/occu/lite-ca-certificates 1
/usr/libexec/occu/lite-classic-rpc-conf 1
/usr/libexec/occu/lite-starting-page 1
/usr/libexec/openccu-container/bmcond.sh 1
/usr/libexec/openccu-container/hmipserver.sh 7
/usr/libexec/openccu-container/hmm.sh 1
/usr/libexec/openccu-container/lighttpd.sh 1
/usr/libexec/openccu-container/occulited.sh 1
/usr/libexec/openccu-container/prepare.sh 1
/usr/libexec/openccu-container/restore.sh 1
/usr/sbin/lighttpd 1
```

Reading: the lite scripts that run in a container are `lite-ca-certificates`, `lite-classic-rpc-conf` and `lite-starting-page` (called by `prepare.sh`). `occulited` runs `/usr/bin/systemctl` (8 times, `is-active` of the four daemons) and `/usr/bin/hostname`, `uname`, `jq`, `curl` are used by the `image/` scripts; the new image needs all of them. The radio, restore and add-on paths were not exercised by this run, so `lite-radio-gate`, `lite-extension-dirs`, `lite-addon-rc` and the three scripts named only in `occulited` source are decided by the grep list below.

Grep list (the documented complement): absolute paths named in `build/occulited-src` (`*.go`), counted by occurrences.

`/usr/libexec/occu/`: `lite-addon-rc` 7, `lite-dhcp6` 8, `lite-ca-certificates` 6, `lite-extension-dirs` 6, `lite-addon-own` 2, `lite-journal-persist` 1, `lite-radio-gate` 1.

Other absolute programs (most used): `/sbin/ip` 31, `/bin/install_addon` 23, `/bin/restoreBackup.sh` 22, `/bin/crypttool` 20, `/sbin/resolvconf` 18, `/bin/createBackup.sh` 17, `/sbin/udhcpc` 13, `/sbin/poweroff` 13, `/bin/eq3configcmd` 10, `/bin/detect_radio_module` 8, `/bin/updateTZ.sh` 7, `/bin/cronBackup.sh` 7, `/bin/SetInterfaceClock` 7, `/usr/sbin/lighttpd` 4, `/usr/bin/systemctl` 3, `/bin/tclsh` 3 (not taken); by name: `journalctl` 6, `chronyc` 3, `systemctl` 2, `dmesg` 2, `tar` 2, `sh` 4. These are appliance calls; the container mode does not reach most of them. The closure test of step 17.10 (`tests/required-paths.txt`) decides which are required.
