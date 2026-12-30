################################################################################
#
# detect_radio_module
#
# Alexander Reinert <alex@areinert.de>
# https://github.com/alexreinert/piVCCU/tree/master/detect_radio_module
#
# openccu-lite builds it from its piVCCU fork at the same commit as generic_raw_uart (task 373;
# a pin change sets both):
# https://git.openccu-lite.de/openccu-lite/piVCCU/src/branch/lite
#
################################################################################

DETECT_RADIO_MODULE_VERSION = v3.0.2
# buildroot's git method from git.openccu-lite.de (task 612; GitHub's tag archive until 3.0.0-beta.0)
DETECT_RADIO_MODULE_SITE = https://git.openccu-lite.de/openccu-lite/piVCCU.git
DETECT_RADIO_MODULE_SITE_METHOD = git
DETECT_RADIO_MODULE_LICENSE = Apache-2.0
DETECT_RADIO_MODULE_LICENSE_FILES = LICENSE

define DETECT_RADIO_MODULE_BUILD_CMDS
	$(TARGET_MAKE_ENV) $(MAKE) CXX="$(TARGET_CXX)" \
		CXXFLAGS="$(TARGET_CXXFLAGS) -pthread" \
		LDFLAGS="$(TARGET_LDFLAGS) -pthread" -C $(@D)/detect_radio_module
endef

define DETECT_RADIO_MODULE_INSTALL_TARGET_CMDS
	$(INSTALL) -D -m 0755 $(@D)/detect_radio_module/detect_radio_module $(TARGET_DIR)/bin/detect_radio_module
endef

$(eval $(generic-package))
