fio --name=seq-test \
    --filename=fiotest-sequential.tmp \
    --ioengine=libaio \
    --direct=1 \
    --rw=readwrite \
    --bs=1M \
    --size=1G \
    --numjobs=1 \
    --runtime=15 \
    --group_reporting
