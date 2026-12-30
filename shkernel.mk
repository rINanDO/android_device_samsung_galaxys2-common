#
# Copyright (C) 2012 The CyanogenMod Project
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#      http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.
#

LOCAL_PATH := $(call my-dir)

# For Galaxy S2 the ramdisk.img is embedded uncompressed in zImage as ramdisk.cpio,
# The ramdisk must be installed and uncompressed before the kernel starts building.
UNCOMPRESSED_RAMDISK := $(PRODUCT_OUT)/ramdisk.cpio
$(UNCOMPRESSED_RAMDISK): $(INSTALLED_RAMDISK_TARGET)
	@echo "Building uncompressed ramdisk"	
	$(hide) $(MKBOOTFS) -d $(TARGET_OUT) $(TARGET_RAMDISK_OUT) > $@
	$(call pretty,"Uncompressed ramdisk is build: $@")

$(KERNEL_OUT): $(UNCOMPRESSED_RAMDISK)
	mkdir -p $(KERNEL_OUT)

# The kernel console on ttySAC2 (the UART of the micro-USB port, read with a
# JIG cable) is only for test builds, which are made with WITH_ADB_INSECURE.
# Release builds leave it out of CONFIG_CMDLINE. The stamp holds the choice,
# so the kernel config is made again when switching between both.
ifeq ($(WITH_ADB_INSECURE),true)
KERNEL_UART_CONSOLE := true
else
KERNEL_UART_CONSOLE := false
KERNEL_DEFCONFIG_CMDLINE := $(shell sed -n 's/^CONFIG_CMDLINE="\(.*\)"$$/\1/p' $(BASE_KERNEL_DEFCONFIG_SRC))
KERNEL_CONFIG_OVERRIDE := CONFIG_CMDLINE=\"$(filter-out console=ttySAC2%,$(KERNEL_DEFCONFIG_CMDLINE))\"
endif
KERNEL_UART_CONSOLE_STAMP := $(TARGET_OUT_INTERMEDIATES)/KERNEL_UART_CONSOLE
$(shell mkdir -p $(dir $(KERNEL_UART_CONSOLE_STAMP)); \
	echo $(KERNEL_UART_CONSOLE) | cmp -s - $(KERNEL_UART_CONSOLE_STAMP) || \
	echo $(KERNEL_UART_CONSOLE) > $(KERNEL_UART_CONSOLE_STAMP))
$(KERNEL_CONFIG): $(KERNEL_UART_CONSOLE_STAMP)
