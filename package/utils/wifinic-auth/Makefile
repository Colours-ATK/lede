include $(TOPDIR)/rules.mk

PKG_NAME:=wifinic-auth
PKG_VERSION:=1.0
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/wifinic-auth
  SECTION:=utils
  CATEGORY:=Utilities
  TITLE:=wifinic root password verify/set helper
endef

define Package/wifinic-auth/description
  Verify and update /etc/shadow passwords for the wifinic web UI.
endef

define Build/Prepare
	mkdir -p $(PKG_BUILD_DIR)
	$(CP) ./src/* $(PKG_BUILD_DIR)/
endef

define Build/Compile
	$(TARGET_CC) $(TARGET_CFLAGS) -o $(PKG_BUILD_DIR)/wifinic-auth $(PKG_BUILD_DIR)/wifinic_auth.c $(TARGET_LDFLAGS)
endef

define Package/wifinic-auth/install
	$(INSTALL_DIR) $(1)/usr/sbin
	$(INSTALL_BIN) $(PKG_BUILD_DIR)/wifinic-auth $(1)/usr/sbin/wifinic-auth
endef

$(eval $(call BuildPackage,wifinic-auth))
