# Find why your Mac was slow, hot or low on battery

barograph recorded what each app did, so you can go back to the time of the problem and see
which app caused it. You need [barograph on your Mac](../../README.md#install), and it must have
been on at that time.

## Start here

1. Run `barograph` to open *macOS Overview*.
2. At the top right, select a time range that includes the problem.
3. Look at *System states*. A color that changes shows when memory was short or the Mac was hot.
4. Drag the pointer across that time in any chart. All the charts zoom to it.

Then go to your problem below.

## My Mac was slow

1. Look at *Memory pressure* in *System states*. If it shows *Warning* or *Critical*, memory was
   short: *Top processes by memory (footprint)* shows the largest apps.
2. If memory was normal, look at *Top processes by CPU*. The largest color is the app that used
   the CPU the most.
3. If CPU use was low too, look at *Top processes by disk writes*.

## My Mac was hot, or the fans were loud

1. Look at *Fan speed*, under *GPU, power & thermals*. A line that goes up shows when the fans became
   loud. A MacBook Air has no fan: use *Thermal state* in step 2.
2. Look at *Thermal state* in *System states*. *Fair*, *Serious* and *Critical* mean that macOS
   saw too much heat.
3. Go back some minutes. Fans speed up after the Mac gets hot, so the cause comes before the noise.
4. Compare *Top processes by CPU* and *GPU utilization* at that time. Heat comes from one of
   them in most cases.

## The battery went down too fast

1. Select the time when the Mac was on battery. *Power* in *System states* shows it.
2. Look at *Top processes by energy*.
3. Look at *Top processes by wakeups*. An app that wakes the CPU many times each second uses
   battery, even with a low CPU use.

## An app uses more and more memory

1. Open *macOS Process Explorer*, and select the last seven days.
2. In *Name regex*, type the app's name between `.*` and `.*`, for example `.*Chrome.*`.
3. Look at *Memory footprint*. A *memory leak* goes up, and comes down only when the app quits.

If you find a leak, quit the app and open it again. Then tell its developer.

## Something writes a lot to my disk

Look at *Top processes by disk writes*.

## Do I need more memory?

Select the last 30 days. If *Memory pressure* is often *Warning* or *Critical* during your usual
work, more memory helps. A high *Memory used* does not mean that memory is short: macOS uses
free memory on purpose.

## Next

- [Read the dashboards](read-dashboards.md) explains the values.
- If the cause is a system process, [record every process](root-exporter.md) to see it.
- [Ask an AI agent](ask-an-agent.md) to do this search for you.
