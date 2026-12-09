#####################################################
# Lanchon REPIT - i9100 LineageOS 24.0 layout       #
#####################################################

#####################################################
# Lanchon REPIT is free software licensed under     #
# the GNU General Public License (GPL) version 3    #
# and any later version.                            #
#####################################################

### i9100, LineageOS 24.0 partition layout
#
# Sourced after REPIT's galaxy-s2/common.sh and exynos-4210/i9100.sh: the
# functions here replace theirs. The defaults give the layout of
# i9100-LOS-24.0.pit:
#
#   RECOVERY   32 MiB   keep    (TWRP 3.6.1 is larger than the stock 8 MiB)
#   CACHE      76 MiB   wipe    (RECOVERY grows into it; MODEM does not move)
#   FACTORYFS   2 GiB   keep    (system)
#   DATAFS     max      keep    (data)
#   UMS         8 MiB   wipe    (unused; internal storage is /data/media)
#   HIDDEN      8 MiB   keep    (/misc and the Magisk ramdisk slot, raw;
#                               zero-filled when it must shrink)
#
# Like stock REPIT the package name can override them, e.g.
# ...-system=3G-...zip. After the GPT is rewritten the PIT that Odin and the
# bootloader read (sector 34) is updated to the same layout.

device_initPartitions() {

    # the crypto footer size (fstab: length=-16384 on DATAFS):
    local footerSize=$(( 16384 / sectorSize ))

    #               <gpt-number>  <gpt-name>  <friendly-name> <conf-defaults>     <crypto-footer>
    initPartition    6  RECOVERY    recovery        "32M keep raw"      0
    initPartition    7  CACHE       cache           "max wipe ext4"     0
    initPartition    9  FACTORYFS   system          "2G keep ext4"      0
    initPartition   10  DATAFS      data            "max keep ext4"     $footerSize
    initPartition   11  UMS         sdcard          "min wipe vfat"     0
    initPartition   12  HIDDEN      hidden          "min keep raw"      0

    configurablePartitions="6 7 9 10 11 12"

}

device_setup() {

    partitionCount=12

    # 'boot': RECOVERY and CACHE, between KERNEL and MODEM. MODEM stays where
    # it is, so whatever reads its offset from the PIT still finds it.
    # 'main': FACTORYFS to HIDDEN, from MODEM to the end of the eMMC.
    allHeaps="boot main"

    moveDataChunkSize=$(( 256 * MiB ))

    detectBlockDeviceHeapRange

    heapAlignment=$(( 4 * MiB ))

    pitCheck

}

device_setupHeap_boot() {
    heapPartitions="6 7"
    heapStart=$(parOldEnd 5)
    heapEnd=$(parOldStart 8)
}

device_setupHeap_main() {
    heapPartitions="$(seq 9 12)"
    heapStart=$(parOldEnd 8)
    heapEnd=$deviceHeapEnd
}

### raw partitions
#
# Stock REPIT can only move a raw partition. RECOVERY must grow (its image
# stays at the start, the new space after it is unused). HIDDEN holds /misc
# and the Magisk ramdisk slot (1 MiB in) when it already has the LOS-24.0
# size; when it must shrink (the stock 512 MiB 'preload') its contents are
# not ours, and it is zero-filled instead.

processPar_raw_keep_dry() {

    local n=$1
    local dev=$2
    local oldStart=$3
    local oldSize=$4
    local newStart=$5
    local newSize=$6

    if [ $(( newSize < oldSize )) -ne 0 ]; then
        if [ "$(parGet $n pname)" == "HIDDEN" ]; then
            processPar_raw_wipe_dry "$@"
            return
        fi
        fatal "$(parName $n): cannot shrink a raw partition without losing its contents (use '+wipe' to zero-fill it)"
    fi
    if [ $(( newStart != oldStart )) -ne 0 ]; then
        info "will move the raw partition"
    fi
    if [ $(( newSize > oldSize )) -ne 0 ]; then
        info "will enlarge the raw partition (its contents stay at its start)"
    fi

}

processPar_raw_keep_wet() {

    local n=$1
    local dev=$2
    local oldStart=$3
    local oldSize=$4
    local newStart=$5
    local newSize=$6

    if [ $(( newSize < oldSize )) -ne 0 ]; then
        if [ "$(parGet $n pname)" == "HIDDEN" ]; then
            processPar_raw_wipe_wet "$@"
            return
        fi
        fatal "assertion failed: cannot shrink raw partitions"
    fi
    if [ $(( newStart != oldStart )) -ne 0 ]; then
        info "moving the raw partition"
        processParMove $n $oldStart $newStart $oldSize
    fi
    if [ $(( newSize > oldSize )) -ne 0 ]; then
        info "enlarging the partition entry"
        processParRecreate $n $newStart $oldSize $newStart $newSize
    fi

}

processPar_raw_wipe_dry() {

    local n=$1
    local dev=$2
    local oldStart=$3
    local oldSize=$4
    local newStart=$5
    local newSize=$6

    info "will zero-fill the raw partition ($(printSizeMiB $newSize))"

}

processPar_raw_wipe_wet() {

    local n=$1
    local dev=$2
    local oldStart=$3
    local oldSize=$4
    local newStart=$5
    local newSize=$6

    processParRecreate $n $oldStart $oldSize $newStart $newSize
    info "zero-filling the raw partition"
    dd if=/dev/zero of=$dev bs=$sectorSize count=$newSize conv=noerror,sync 2>/dev/null

}

### PIT
#
# Samsung's partition table (what Odin flashes with Re-Partition) is stored at
# sector 34, after the GPT entries. REPIT changes only the GPT; without this an
# Odin flash would still write to the old offsets (a 32 MiB TWRP into an 8 MiB
# RECOVERY). The PIT is checked before anything changes and updated last.
#
# PIT: 28-byte header (magic 0x12349876, entry count), then 132-byte entries:
# block start at +20, block count at +24, partition name at +36 (32 bytes).

pitSector=34
pitMagic=305436790      # 0x12349876

pitU32() {
    dd if="$1" bs=1 skip=$2 count=4 2>/dev/null | hexdump -v -e '1/4 "%u"'
}

pitPutU32() {
    local v=$3
    printf "\\$(printf %o $(( v & 255 )))\\$(printf %o $(( (v >> 8) & 255 )))\\$(printf %o $(( (v >> 16) & 255 )))\\$(printf %o $(( (v >> 24) & 255 )))" \
        | dd of="$1" bs=1 seek=$2 count=4 conv=notrunc 2>/dev/null
}

pitEntryName() {
    dd if="$1" bs=1 skip=$(( $2 + 36 )) count=32 2>/dev/null | tr -d '\000'
}

gptName() {
    sed -n 's/^PARTNAME=//p' ${spar}$1/uevent
}

# prints the byte offset of the PIT entry named $2 in PIT file $1
pitFind() {
    local i=0
    while [ $i -lt $pitCount ]; do
        local o=$(( 28 + i * 132 ))
        if [ "$(pitEntryName "$1" $o)" == "$2" ]; then
            echo $o
            return
        fi
        i=$(( i + 1 ))
    done
}

pitCheck() {

    info "checking the Samsung partition table (PIT)"

    pitOk=""
    checkTool hexdump
    checkTool tr
    checkTool cmp

    pitFile=$tdir/pit.old
    dd if=$ddev of=$pitFile bs=$sectorSize skip=$pitSector count=8 2>/dev/null
    if [ "$(pitU32 $pitFile 0)" != "$pitMagic" ]; then
        warning "no PIT found at sector $pitSector: only the GPT will be changed"
        return
    fi
    pitCount=$(pitU32 $pitFile 4)
    if [ $(( pitCount < 1 || pitCount > 30 )) -ne 0 ]; then
        warning "the PIT has $pitCount entries: only the GPT will be changed"
        return
    fi

    local n
    for n in $(seq 1 $partitionCount); do
        local name="$(gptName $n)"
        local o="$(pitFind $pitFile "$name")"
        if [ -z "$o" ]; then
            warning "partition #$n '$name' is not in the PIT: only the GPT will be changed"
            return
        fi
        # partitions REPIT does not touch must already agree
        case " 6 7 9 10 11 12 " in
            *" $n "*) ;;
            *)
                if [ "$(pitU32 $pitFile $(( o + 20 )))" != "$(parOldStart $n)" ] || [ "$(pitU32 $pitFile $(( o + 24 )))" != "$(parOldSize $n)" ]; then
                    warning "partition #$n '$name' differs between the PIT and the GPT: only the GPT will be changed"
                    return
                fi
                ;;
        esac
    done

    pitOk=1
    info "the PIT will be updated to the new layout"

}

pitUpdate() {

    if [ -z "$pitOk" ]; then
        warning "the PIT was not updated: do not flash with Odin before re-partitioning with i9100-LOS-24.0.pit"
        return
    fi

    info "updating the PIT"
    local new=$tdir/pit.new
    cp $pitFile $new
    local n
    for n in 6 7 9 10 11 12; do
        local o="$(pitFind $new "$(gptName $n)")"
        pitPutU32 $new $(( o + 20 )) $(parOldStart $n)
        pitPutU32 $new $(( o + 24 )) $(parOldSize $n)
    done
    dd if=$new of=$ddev bs=$sectorSize seek=$pitSector count=8 conv=notrunc 2>/dev/null
    sync
    blockdev --flushbufs $ddev
    dd if=$ddev of=$tdir/pit.check bs=$sectorSize skip=$pitSector count=8 2>/dev/null
    if ! cmp -s $new $tdir/pit.check; then
        fatal "the PIT could not be written: re-partition with i9100-LOS-24.0.pit in Odin before flashing anything with Odin"
    fi
    for n in 6 7 9 10 11 12; do
        info "PIT: $(gptName $n) start $(parOldStart $n) size $(parOldSize $n) sectors"
    done

}

flushBuffers() {

    info "flushing buffers"

    sync
    blockdev --flushbufs $ddev
    sleep 3

    pitUpdate

}
