//+------------------------------------------------------------------+
//|                                    Gold_Scalper_FTV_v2.mq4      |
//|                   ACCURATE VIDYA Implementation from Pine Script |
//|                            Fibonacci + TwoPole + VIDYA Strategy  |
//+------------------------------------------------------------------+
#property copyright "Gold Scalper FTV v2 - Accurate VIDYA"
#property version   "2.00"
#property strict

//--- Input Parameters
//=== VIDYA Settings (Match Pine Script) ===
input int VIDYA_Length = 10;              // VIDYA Length (alpha calculation)
input int VIDYA_Momentum = 20;            // VIDYA Momentum (CMO period)
input int VIDYA_Smoothing = 15;           // VIDYA SMA Smoothing
input double Band_Distance = 2.0;         // ATR Band Distance Multiplier
input int Band_ATR_Period = 200;          // ATR Period for Bands

//=== Two Pole Settings ===
input int TwoPole_Period = 15;            // Two Pole Filter Period
input double TwoPole_Min_Slope = 0.0002;  // Minimum Two Pole Slope

//=== Fibonacci Settings ===
input int Fib_Swing_Period = 50;          // Swing High/Low Lookback
input int Fib_Pullback_Lookback = 10;     // Pullback Search Period

//=== Entry Filters ===
input int RSI_Period = 14;                // RSI Period
input int RSI_Buy_Min = 40;               // RSI Buy Min
input int RSI_Buy_Max = 70;               // RSI Buy Max
input int RSI_Sell_Min = 30;              // RSI Sell Min
input int RSI_Sell_Max = 60;              // RSI Sell Max
input double Volume_Multiplier = 1.3;     // Volume Multiplier
input double VIDYA_Bounce_Buffer = 0.30;  // VIDYA Bounce Buffer (USD)

//=== Risk Management ===
input double Risk_Percent = 1.0;          // Risk Per Trade (%)
input double Max_SL_USD = 10.0;           // Maximum Stop Loss (USD)
input double TP1_Percent = 50.0;          // % Close at TP1
input double TP2_Percent = 30.0;          // % Close at TP2

//=== Time & Spread Filters ===
input int Start_Hour_GMT = 8;             // Start Trading Hour (GMT)
input int End_Hour_GMT = 16;              // End Trading Hour (GMT)
input double Max_Spread = 0.15;           // Maximum Spread (USD)
input double Min_ATR = 2.0;               // Minimum ATR

//=== Exit Settings ===
input bool Use_VIDYA_Exit = true;         // Exit on VIDYA Cross
input bool Use_Band_Exit = true;          // Exit on Band Cross
input double Trail_ATR_Multiplier = 0.8;  // Trailing Stop ATR Multiplier

//=== System ===
input int Magic_Number = 77788;           // Magic Number
input string Comment_Text = "FTV_v2";     // Order Comment

//--- Global Variables
double VIDYABuffer[];          // Raw VIDYA
double VIDYASmoothedBuffer[];  // Smoothed VIDYA (SMA 15)
double UpperBandBuffer[];      // Upper Band (VIDYA + ATR)
double LowerBandBuffer[];      // Lower Band (VIDYA - ATR)
double TwoPoleBuffer[];
double CMOBuffer[];
bool TrendIsUp[];              // Trend direction from bands

datetime lastBarTime = 0;

struct OrderInfo {
    double tp1;
    double tp2;
    double entry_vidya;
    double entry_fib;
    bool partial1_closed;
    bool partial2_closed;
    double original_lots;
};

#define MAX_ORDERS 100
OrderInfo orderData[MAX_ORDERS];

//+------------------------------------------------------------------+
//| Expert initialization function                                   |
//+------------------------------------------------------------------+
int OnInit()
{
    Print("========================================");
    Print("=== Gold Scalper FTV v2.0 - ACCURATE VIDYA ===");
    Print("========================================");
    Print("VIDYA Length: ", VIDYA_Length);
    Print("VIDYA Momentum: ", VIDYA_Momentum);
    Print("VIDYA Smoothing: SMA(", VIDYA_Smoothing, ")");
    Print("Band Distance: ATR(", Band_ATR_Period, ") * ", Band_Distance);
    Print("Two Pole Period: ", TwoPole_Period);
    Print("Fibonacci Swing: ", Fib_Swing_Period);
    Print("Risk: ", Risk_Percent, "% | Max SL: $", Max_SL_USD);
    Print("Max Spread: $", Max_Spread);
    Print("========================================");

    // Check minimum bars
    int min_bars = MathMax(VIDYA_Momentum + VIDYA_Smoothing, Band_ATR_Period) + 20;
    if(Bars < min_bars) {
        Print("ERROR: Not enough bars. Need ", min_bars, ", have ", Bars);
        return(INIT_FAILED);
    }

    // Resize buffers
    ArrayResize(VIDYABuffer, Bars);
    ArrayResize(VIDYASmoothedBuffer, Bars);
    ArrayResize(UpperBandBuffer, Bars);
    ArrayResize(LowerBandBuffer, Bars);
    ArrayResize(TwoPoleBuffer, Bars);
    ArrayResize(CMOBuffer, Bars);
    ArrayResize(TrendIsUp, Bars);

    // Initialize order data
    for(int i = 0; i < MAX_ORDERS; i++) {
        orderData[i].tp1 = 0;
        orderData[i].tp2 = 0;
        orderData[i].entry_vidya = 0;
        orderData[i].entry_fib = 0;
        orderData[i].partial1_closed = false;
        orderData[i].partial2_closed = false;
        orderData[i].original_lots = 0;
    }

    // Initial calculation
    CalculateVIDYA();
    CalculateTwoPole();

    return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
//| Expert deinitialization function                                 |
//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
    Comment("");
    Print("=== Gold Scalper FTV v2.0 Stopped ===");
}

//+------------------------------------------------------------------+
//| Expert tick function                                             |
//+------------------------------------------------------------------+
void OnTick()
{
    // Only recalculate on new bar
    bool newBar = false;
    if(Time[0] != lastBarTime) {
        lastBarTime = Time[0];
        newBar = true;

        // Update indicators
        CalculateVIDYA();
        CalculateTwoPole();
    }

    // Manage existing orders (every tick)
    ManageOrders();

    // Draw dashboard
    DrawDashboard();

    // Only check for new trades on new bar
    if(!newBar) return;

    // Check basic filters first
    if(!PassBasicFilters()) return;
    if(OrdersTotal() > 0) return; // One trade at a time

    // Get ATR
    double atr = iATR(Symbol(), 0, 14, 1);
    if(atr < Min_ATR) return;

    //=== LAYER 1: VIDYA TREND (Using Bands) ===
    double vidya_smoothed = VIDYASmoothedBuffer[1];
    double upper_band = UpperBandBuffer[1];
    double lower_band = LowerBandBuffer[1];
    bool trend_up = TrendIsUp[1];

    // CMO strength check
    double cmo_strength = MathAbs(CMOBuffer[1]);
    bool high_momentum = (cmo_strength > 0.30);

    // Additional confirmation: price above/below smoothed VIDYA
    bool vidya_confirms_up = (Close[1] > vidya_smoothed) && trend_up;
    bool vidya_confirms_down = (Close[1] < vidya_smoothed) && !trend_up;

    //=== LAYER 2: TWO POLE CONFIRMATION ===
    double tp_0 = TwoPoleBuffer[1];
    double tp_1 = TwoPoleBuffer[2];
    double tp_slope = tp_0 - tp_1;

    bool twopole_uptrend = (tp_0 > tp_1) && (tp_slope > TwoPole_Min_Slope);
    bool twopole_downtrend = (tp_0 < tp_1) && (tp_slope < -TwoPole_Min_Slope);

    //=== LAYER 3: FIBONACCI SETUP ===
    int high_bar = iHighest(Symbol(), 0, MODE_HIGH, Fib_Swing_Period, 2);
    int low_bar = iLowest(Symbol(), 0, MODE_LOW, Fib_Swing_Period, 2);

    double swing_high = High[high_bar];
    double swing_low = Low[low_bar];
    double fib_range = swing_high - swing_low;

    if(fib_range < 1.0) return; // Range too small

    bool is_uptrend = (low_bar < high_bar);

    double fib_0, fib_382, fib_50, fib_618, fib_100;

    if(is_uptrend) {
        fib_0   = swing_high;
        fib_382 = swing_high - (fib_range * 0.382);
        fib_50  = swing_high - (fib_range * 0.5);
        fib_618 = swing_high - (fib_range * 0.618);
        fib_100 = swing_low;
    } else {
        fib_0   = swing_low;
        fib_382 = swing_low + (fib_range * 0.382);
        fib_50  = swing_low + (fib_range * 0.5);
        fib_618 = swing_low + (fib_range * 0.618);
        fib_100 = swing_high;
    }

    //=== BUY SIGNAL ===
    if(is_uptrend && vidya_confirms_up && twopole_uptrend && high_momentum) {

        // Find Fibonacci pullback
        bool fib_pullback = false;
        int pullback_bar = 0;
        double pullback_low = 0;

        for(int i = 2; i <= Fib_Pullback_Lookback + 1; i++) {
            if(Low[i] >= fib_618 && Low[i] <= fib_382) {
                if(!fib_pullback || Low[i] < pullback_low) {
                    fib_pullback = true;
                    pullback_bar = i;
                    pullback_low = Low[i];
                }
            }
        }

        if(fib_pullback) {
            // RSI check
            double rsi = iRSI(Symbol(), 0, RSI_Period, PRICE_CLOSE, 1);
            double rsi_prev = iRSI(Symbol(), 0, RSI_Period, PRICE_CLOSE, 2);

            // Volume check
            double avg_vol = 0;
            for(int i = 2; i <= 11; i++) avg_vol += Volume[i];
            avg_vol = avg_vol / 10;

            // VIDYA bounce confirmation - check against lower band
            bool vidya_bounce = (pullback_low <= lower_band + VIDYA_Bounce_Buffer) &&
                                (Close[1] > lower_band);

            // Entry trigger
            if(Close[1] > High[pullback_bar] &&
               rsi > RSI_Buy_Min && rsi < RSI_Buy_Max && rsi > rsi_prev &&
               Volume[1] > avg_vol * Volume_Multiplier &&
               vidya_bounce) {

                OpenBuyOrder(pullback_low, vidya_smoothed, lower_band, tp_0, atr, fib_0, fib_range, cmo_strength);
            }
        }
    }

    //=== SELL SIGNAL ===
    if(!is_uptrend && vidya_confirms_down && twopole_downtrend && high_momentum) {

        bool fib_pullback = false;
        int pullback_bar = 0;
        double pullback_high = 0;

        for(int i = 2; i <= Fib_Pullback_Lookback + 1; i++) {
            if(High[i] <= fib_618 && High[i] >= fib_382) {
                if(!fib_pullback || High[i] > pullback_high) {
                    fib_pullback = true;
                    pullback_bar = i;
                    pullback_high = High[i];
                }
            }
        }

        if(fib_pullback) {
            double rsi = iRSI(Symbol(), 0, RSI_Period, PRICE_CLOSE, 1);
            double rsi_prev = iRSI(Symbol(), 0, RSI_Period, PRICE_CLOSE, 2);

            double avg_vol = 0;
            for(int i = 2; i <= 11; i++) avg_vol += Volume[i];
            avg_vol = avg_vol / 10;

            bool vidya_bounce = (pullback_high >= upper_band - VIDYA_Bounce_Buffer) &&
                                (Close[1] < upper_band);

            if(Close[1] < Low[pullback_bar] &&
               rsi < RSI_Sell_Max && rsi > RSI_Sell_Min && rsi < rsi_prev &&
               Volume[1] > avg_vol * Volume_Multiplier &&
               vidya_bounce) {

                OpenSellOrder(pullback_high, vidya_smoothed, upper_band, tp_0, atr, fib_0, fib_range, cmo_strength);
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Calculate VIDYA - ACCURATE Implementation from Pine Script       |
//+------------------------------------------------------------------+
void CalculateVIDYA()
{
    int total_bars = Bars;
    int required_bars = VIDYA_Momentum + VIDYA_Smoothing + 10;

    if(total_bars < required_bars) {
        Print("ERROR: Not enough bars for VIDYA calculation");
        return;
    }

    // Resize buffers if needed
    if(ArraySize(VIDYABuffer) < total_bars) {
        ArrayResize(VIDYABuffer, total_bars);
        ArrayResize(VIDYASmoothedBuffer, total_bars);
        ArrayResize(UpperBandBuffer, total_bars);
        ArrayResize(LowerBandBuffer, total_bars);
        ArrayResize(CMOBuffer, total_bars);
        ArrayResize(TrendIsUp, total_bars);
    }

    // Initialize first value
    if(VIDYABuffer[total_bars-1] == 0) {
        VIDYABuffer[total_bars-1] = Close[total_bars-1];
    }

    // Calculate VIDYA (only recent bars for optimization)
    int start_bar = MathMin(200, total_bars - 2);

    for(int i = start_bar; i >= 0; i--) {

        // Step 1: Calculate CMO (Chande Momentum Oscillator)
        // This matches Pine Script: momentum = ta.change(src)
        double sum_pos_momentum = 0;
        double sum_neg_momentum = 0;

        for(int j = 0; j < VIDYA_Momentum; j++) {
            int idx = i + j;
            if(idx >= total_bars - 1) continue;

            double momentum = Close[idx] - Close[idx + 1];  // ta.change(src)

            if(momentum >= 0)
                sum_pos_momentum += momentum;
            else
                sum_neg_momentum += MathAbs(momentum);
        }

        // Calculate absolute CMO
        double abs_cmo = 0;
        if(sum_pos_momentum + sum_neg_momentum != 0) {
            abs_cmo = MathAbs(100.0 * (sum_pos_momentum - sum_neg_momentum) /
                             (sum_pos_momentum + sum_neg_momentum));
        }

        CMOBuffer[i] = abs_cmo / 100.0;  // Store as 0-1 range

        // Step 2: Calculate VIDYA
        // alpha = 2 / (vidya_length + 1)
        double alpha = 2.0 / (VIDYA_Length + 1);

        // vidya = alpha * abs_cmo / 100 * src + (1 - alpha * abs_cmo / 100) * vidya[1]
        double vidya_alpha = alpha * abs_cmo / 100.0;

        VIDYABuffer[i] = vidya_alpha * Close[i] + (1 - vidya_alpha) * VIDYABuffer[i+1];
    }

    // Step 3: Apply SMA smoothing (CRITICAL - missing in old version!)
    // ta.sma(vidya_value, 15)
    for(int i = start_bar; i >= 0; i--) {

        if(i + VIDYA_Smoothing >= total_bars) {
            VIDYASmoothedBuffer[i] = VIDYABuffer[i];
            continue;
        }

        double sum = 0;
        for(int j = 0; j < VIDYA_Smoothing; j++) {
            sum += VIDYABuffer[i + j];
        }

        VIDYASmoothedBuffer[i] = sum / VIDYA_Smoothing;
    }

    // Step 4: Calculate Upper and Lower Bands
    // upper_band = vidya + atr * band_distance
    // lower_band = vidya - atr * band_distance
    for(int i = start_bar; i >= 0; i--) {

        double atr = iATR(Symbol(), 0, Band_ATR_Period, i);

        UpperBandBuffer[i] = VIDYASmoothedBuffer[i] + (atr * Band_Distance);
        LowerBandBuffer[i] = VIDYASmoothedBuffer[i] - (atr * Band_Distance);
    }

    // Step 5: Determine Trend Direction
    // if ta.crossover(source, upper_band) => trend_up = true
    // if ta.crossunder(source, lower_band) => trend_up = false

    // Initialize first trend
    if(i == start_bar) {
        TrendIsUp[start_bar] = Close[start_bar] > VIDYASmoothedBuffer[start_bar];
    }

    for(int i = start_bar - 1; i >= 0; i--) {

        bool prev_trend = TrendIsUp[i + 1];

        // Check crossover upper band (bullish)
        if(Close[i] > UpperBandBuffer[i] && Close[i+1] <= UpperBandBuffer[i+1]) {
            TrendIsUp[i] = true;
        }
        // Check crossunder lower band (bearish)
        else if(Close[i] < LowerBandBuffer[i] && Close[i+1] >= LowerBandBuffer[i+1]) {
            TrendIsUp[i] = false;
        }
        // No cross - keep previous trend
        else {
            TrendIsUp[i] = prev_trend;
        }
    }
}

//+------------------------------------------------------------------+
//| Calculate Two Pole Filter                                        |
//+------------------------------------------------------------------+
void CalculateTwoPole()
{
    int total_bars = Bars;
    if(total_bars < TwoPole_Period + 10) {
        Print("ERROR: Not enough bars for TwoPole calculation");
        return;
    }

    if(ArraySize(TwoPoleBuffer) < total_bars) {
        ArrayResize(TwoPoleBuffer, total_bars);
    }

    double a = MathExp(-1.414 * 3.14159 / TwoPole_Period);
    double b = 2 * a * MathCos(1.414 * 3.14159 / TwoPole_Period);

    double c2 = b;
    double c3 = -a * a;
    double c1 = 1 - c2 - c3;

    if(TwoPoleBuffer[total_bars-1] == 0) {
        TwoPoleBuffer[total_bars-1] = Close[total_bars-1];
        TwoPoleBuffer[total_bars-2] = Close[total_bars-2];
    }

    int start_bar = MathMin(200, total_bars - 3);

    for(int i = start_bar; i >= 0; i--) {
        double price_avg = (Close[i] + Close[i+1]) / 2;
        TwoPoleBuffer[i] = c1 * price_avg +
                           c2 * TwoPoleBuffer[i+1] +
                           c3 * TwoPoleBuffer[i+2];
    }
}

//+------------------------------------------------------------------+
//| Open Buy Order                                                   |
//+------------------------------------------------------------------+
void OpenBuyOrder(double pullback_low, double vidya, double lower_band, double twopole,
                  double atr, double fib_0, double fib_range, double cmo_str)
{
    // Calculate SL - use lower band as reference
    double sl_fib = pullback_low - 0.20;
    double sl_band = lower_band - (atr * 0.5);
    double sl_twopole = twopole - (atr * 0.5);

    double sl = MathMin(sl_fib, MathMin(sl_band, sl_twopole));

    // Max SL limit
    double sl_distance = Ask - sl;
    if(sl_distance > Max_SL_USD) {
        sl = Ask - Max_SL_USD;
        sl_distance = Max_SL_USD;
    }

    if(sl_distance < 0.50) {
        Print("⚠️ SL too tight: ", sl_distance, " - skipping trade");
        return;
    }

    // Calculate TP
    double tp1 = fib_0 + (fib_range * 0.272);
    double tp2 = fib_0 + (fib_range * 0.618);

    if(cmo_str > 0.5) {
        tp2 = fib_0 + (fib_range * 1.0);
    }

    double lot = CalculateLotSize(sl_distance);

    if(lot < MarketInfo(Symbol(), MODE_MINLOT)) {
        Print("⚠️ Lot size too small: ", lot, " - skipping trade");
        return;
    }

    sl = NormalizeDouble(sl, Digits);
    tp1 = NormalizeDouble(tp1, Digits);

    int ticket = OrderSend(Symbol(), OP_BUY, lot, Ask, 3, sl, tp1,
                          Comment_Text + "_BUY", Magic_Number, 0, clrBlue);

    if(ticket > 0) {
        int idx = ticket % MAX_ORDERS;

        orderData[idx].tp1 = tp1;
        orderData[idx].tp2 = tp2;
        orderData[idx].entry_vidya = vidya;
        orderData[idx].entry_fib = pullback_low;
        orderData[idx].partial1_closed = false;
        orderData[idx].partial2_closed = false;
        orderData[idx].original_lots = lot;

        Print("✅ BUY Order #", ticket, " opened at ", Ask);
        Print("   Lot: ", lot, " | SL: ", sl, " ($", DoubleToStr(sl_distance, 2), ")");
        Print("   TP1: ", tp1, " | TP2: ", tp2);
        Print("   VIDYA: ", vidya, " | Lower Band: ", lower_band);
        Print("   CMO: ", DoubleToStr(cmo_str*100, 1), "%");
    } else {
        Print("❌ BUY Order failed: ", GetLastError());
    }
}

//+------------------------------------------------------------------+
//| Open Sell Order                                                  |
//+------------------------------------------------------------------+
void OpenSellOrder(double pullback_high, double vidya, double upper_band, double twopole,
                   double atr, double fib_0, double fib_range, double cmo_str)
{
    double sl_fib = pullback_high + 0.20;
    double sl_band = upper_band + (atr * 0.5);
    double sl_twopole = twopole + (atr * 0.5);

    double sl = MathMax(sl_fib, MathMax(sl_band, sl_twopole));

    double sl_distance = sl - Bid;
    if(sl_distance > Max_SL_USD) {
        sl = Bid + Max_SL_USD;
        sl_distance = Max_SL_USD;
    }

    if(sl_distance < 0.50) {
        Print("⚠️ SL too tight: ", sl_distance, " - skipping trade");
        return;
    }

    double tp1 = fib_0 - (fib_range * 0.272);
    double tp2 = fib_0 - (fib_range * 0.618);

    if(cmo_str > 0.5) {
        tp2 = fib_0 - (fib_range * 1.0);
    }

    double lot = CalculateLotSize(sl_distance);

    if(lot < MarketInfo(Symbol(), MODE_MINLOT)) {
        Print("⚠️ Lot size too small: ", lot, " - skipping trade");
        return;
    }

    sl = NormalizeDouble(sl, Digits);
    tp1 = NormalizeDouble(tp1, Digits);

    int ticket = OrderSend(Symbol(), OP_SELL, lot, Bid, 3, sl, tp1,
                          Comment_Text + "_SELL", Magic_Number, 0, clrRed);

    if(ticket > 0) {
        int idx = ticket % MAX_ORDERS;

        orderData[idx].tp1 = tp1;
        orderData[idx].tp2 = tp2;
        orderData[idx].entry_vidya = vidya;
        orderData[idx].entry_fib = pullback_high;
        orderData[idx].partial1_closed = false;
        orderData[idx].partial2_closed = false;
        orderData[idx].original_lots = lot;

        Print("✅ SELL Order #", ticket, " opened at ", Bid);
        Print("   Lot: ", lot, " | SL: ", sl, " ($", DoubleToStr(sl_distance, 2), ")");
        Print("   TP1: ", tp1, " | TP2: ", tp2);
        Print("   VIDYA: ", vidya, " | Upper Band: ", upper_band);
        Print("   CMO: ", DoubleToStr(cmo_str*100, 1), "%");
    } else {
        Print("❌ SELL Order failed: ", GetLastError());
    }
}

//+------------------------------------------------------------------+
//| Manage Open Orders                                               |
//+------------------------------------------------------------------+
void ManageOrders()
{
    for(int i = OrdersTotal() - 1; i >= 0; i--) {
        if(!OrderSelect(i, SELECT_BY_POS)) continue;
        if(OrderSymbol() != Symbol()) continue;
        if(OrderMagicNumber() != Magic_Number) continue;

        int ticket = OrderTicket();
        int idx = ticket % MAX_ORDERS;

        double tp1 = orderData[idx].tp1;
        double tp2 = orderData[idx].tp2;
        double atr = iATR(Symbol(), 0, 14, 0);

        if(OrderType() == OP_BUY) {

            // Partial close at TP1
            if(Bid >= tp1 && !orderData[idx].partial1_closed) {

                double close_lots = NormalizeDouble(OrderLots() * (TP1_Percent / 100.0), 2);

                if(close_lots > OrderLots()) close_lots = OrderLots();
                if(close_lots < MarketInfo(Symbol(), MODE_MINLOT)) {
                    close_lots = MarketInfo(Symbol(), MODE_MINLOT);
                }

                if(OrderClose(ticket, close_lots, Bid, 3, clrGreen)) {
                    Print("📊 TP1: Closed ", DoubleToStr(close_lots, 2), " lots at ", Bid);

                    orderData[idx].partial1_closed = true;

                    // Move SL to lower band
                    if(OrderSelect(ticket, SELECT_BY_TICKET)) {
                        double new_sl = LowerBandBuffer[0] - (atr * 0.3);

                        if(new_sl > OrderOpenPrice()) {
                            new_sl = NormalizeDouble(new_sl, Digits);
                        } else {
                            new_sl = NormalizeDouble(OrderOpenPrice() + 0.10, Digits);
                        }

                        if(new_sl > OrderStopLoss() && new_sl < Bid - 0.20) {
                            if(OrderModify(ticket, OrderOpenPrice(), new_sl, tp2, 0, clrBlue)) {
                                Print("🔒 SL moved to: ", new_sl);
                            }
                        }
                    }
                }
            }

            // Partial close at TP2
            if(Bid >= tp2 && orderData[idx].partial1_closed &&
               !orderData[idx].partial2_closed) {

                if(OrderSelect(ticket, SELECT_BY_TICKET)) {

                    double remaining_percent = 100.0 - TP1_Percent;
                    double tp2_of_remaining = (TP2_Percent / remaining_percent) * 100.0;

                    double close_lots = NormalizeDouble(OrderLots() * (tp2_of_remaining / 100.0), 2);

                    if(close_lots > OrderLots()) close_lots = OrderLots();
                    if(close_lots < MarketInfo(Symbol(), MODE_MINLOT)) {
                        close_lots = MarketInfo(Symbol(), MODE_MINLOT);
                    }

                    if(OrderClose(ticket, close_lots, Bid, 3, clrGreen)) {
                        Print("📊 TP2: Closed ", DoubleToStr(close_lots, 2), " lots at ", Bid);
                        orderData[idx].partial2_closed = true;
                    }
                }
            }

            // Dynamic trailing
            if(orderData[idx].partial1_closed) {
                if(OrderSelect(ticket, SELECT_BY_TICKET)) {

                    double band_trail = LowerBandBuffer[0] - (atr * Trail_ATR_Multiplier);
                    double tp_trail = TwoPoleBuffer[0] - (atr * 0.5);
                    double trail_sl = MathMax(band_trail, tp_trail);

                    trail_sl = NormalizeDouble(trail_sl, Digits);

                    if(trail_sl > OrderStopLoss() + 0.15 && trail_sl < Bid - 0.20) {
                        if(OrderModify(ticket, OrderOpenPrice(), trail_sl,
                                   OrderTakeProfit(), 0, clrBlue)) {
                            Print("🔄 Trailing SL: ", trail_sl);
                        }
                    }
                }
            }

            // Band exit signal (NEW!)
            if(Use_Band_Exit && orderData[idx].partial1_closed) {

                // Exit if price crosses below lower band
                bool cross_below_band = (Close[0] < LowerBandBuffer[0] && Close[1] >= LowerBandBuffer[1]);

                if(cross_below_band && MathAbs(CMOBuffer[0]) < 0.2) {
                    if(OrderSelect(ticket, SELECT_BY_TICKET)) {
                        if(OrderClose(ticket, OrderLots(), Bid, 3, clrOrange)) {
                            Print("🚪 Exit: Price crossed below lower band at ", Bid);
                        }
                    }
                }
            }

            // VIDYA exit signal
            if(Use_VIDYA_Exit && orderData[idx].partial1_closed) {

                bool cross_below = (Close[1] < VIDYASmoothedBuffer[1] && Close[2] >= VIDYASmoothedBuffer[2]) ||
                                   (Close[0] < VIDYASmoothedBuffer[0] && Close[1] >= VIDYASmoothedBuffer[1]);

                bool weak_momentum = MathAbs(CMOBuffer[0]) < 0.2;

                if(cross_below && weak_momentum) {
                    if(OrderSelect(ticket, SELECT_BY_TICKET)) {
                        if(OrderClose(ticket, OrderLots(), Bid, 3, clrOrange)) {
                            Print("🚪 Exit: VIDYA reversal at ", Bid);
                        }
                    }
                }
            }
        }

        if(OrderType() == OP_SELL) {

            if(Ask <= tp1 && !orderData[idx].partial1_closed) {

                double close_lots = NormalizeDouble(OrderLots() * (TP1_Percent / 100.0), 2);

                if(close_lots > OrderLots()) close_lots = OrderLots();
                if(close_lots < MarketInfo(Symbol(), MODE_MINLOT)) {
                    close_lots = MarketInfo(Symbol(), MODE_MINLOT);
                }

                if(OrderClose(ticket, close_lots, Ask, 3, clrGreen)) {
                    Print("📊 TP1: Closed ", DoubleToStr(close_lots, 2), " lots at ", Ask);

                    orderData[idx].partial1_closed = true;

                    if(OrderSelect(ticket, SELECT_BY_TICKET)) {
                        double new_sl = UpperBandBuffer[0] + (atr * 0.3);

                        if(new_sl < OrderOpenPrice()) {
                            new_sl = NormalizeDouble(new_sl, Digits);
                        } else {
                            new_sl = NormalizeDouble(OrderOpenPrice() - 0.10, Digits);
                        }

                        if((new_sl < OrderStopLoss() || OrderStopLoss() == 0) && new_sl > Ask + 0.20) {
                            if(OrderModify(ticket, OrderOpenPrice(), new_sl, tp2, 0, clrRed)) {
                                Print("🔒 SL moved to: ", new_sl);
                            }
                        }
                    }
                }
            }

            if(Ask <= tp2 && orderData[idx].partial1_closed &&
               !orderData[idx].partial2_closed) {

                if(OrderSelect(ticket, SELECT_BY_TICKET)) {

                    double remaining_percent = 100.0 - TP1_Percent;
                    double tp2_of_remaining = (TP2_Percent / remaining_percent) * 100.0;

                    double close_lots = NormalizeDouble(OrderLots() * (tp2_of_remaining / 100.0), 2);

                    if(close_lots > OrderLots()) close_lots = OrderLots();
                    if(close_lots < MarketInfo(Symbol(), MODE_MINLOT)) {
                        close_lots = MarketInfo(Symbol(), MODE_MINLOT);
                    }

                    if(OrderClose(ticket, close_lots, Ask, 3, clrGreen)) {
                        Print("📊 TP2: Closed ", DoubleToStr(close_lots, 2), " lots at ", Ask);
                        orderData[idx].partial2_closed = true;
                    }
                }
            }

            if(orderData[idx].partial1_closed) {
                if(OrderSelect(ticket, SELECT_BY_TICKET)) {

                    double band_trail = UpperBandBuffer[0] + (atr * Trail_ATR_Multiplier);
                    double tp_trail = TwoPoleBuffer[0] + (atr * 0.5);
                    double trail_sl = MathMin(band_trail, tp_trail);

                    trail_sl = NormalizeDouble(trail_sl, Digits);

                    if((trail_sl < OrderStopLoss() - 0.15 || OrderStopLoss() == 0) && trail_sl > Ask + 0.20) {
                        if(OrderModify(ticket, OrderOpenPrice(), trail_sl,
                                   OrderTakeProfit(), 0, clrRed)) {
                            Print("🔄 Trailing SL: ", trail_sl);
                        }
                    }
                }
            }

            // Band exit signal (NEW!)
            if(Use_Band_Exit && orderData[idx].partial1_closed) {

                bool cross_above_band = (Close[0] > UpperBandBuffer[0] && Close[1] <= UpperBandBuffer[1]);

                if(cross_above_band && MathAbs(CMOBuffer[0]) < 0.2) {
                    if(OrderSelect(ticket, SELECT_BY_TICKET)) {
                        if(OrderClose(ticket, OrderLots(), Ask, 3, clrOrange)) {
                            Print("🚪 Exit: Price crossed above upper band at ", Ask);
                        }
                    }
                }
            }

            if(Use_VIDYA_Exit && orderData[idx].partial1_closed) {

                bool cross_above = (Close[1] > VIDYASmoothedBuffer[1] && Close[2] <= VIDYASmoothedBuffer[2]) ||
                                   (Close[0] > VIDYASmoothedBuffer[0] && Close[1] <= VIDYASmoothedBuffer[1]);

                bool weak_momentum = MathAbs(CMOBuffer[0]) < 0.2;

                if(cross_above && weak_momentum) {
                    if(OrderSelect(ticket, SELECT_BY_TICKET)) {
                        if(OrderClose(ticket, OrderLots(), Ask, 3, clrOrange)) {
                            Print("🚪 Exit: VIDYA reversal at ", Ask);
                        }
                    }
                }
            }
        }
    }
}

//+------------------------------------------------------------------+
//| Calculate Lot Size                                               |
//+------------------------------------------------------------------+
double CalculateLotSize(double sl_distance_usd)
{
    double risk_usd = AccountBalance() * (Risk_Percent / 100.0);

    double tick_value = MarketInfo(Symbol(), MODE_TICKVALUE);

    if(tick_value <= 0) {
        Print("ERROR: Invalid tick value: ", tick_value);
        return MarketInfo(Symbol(), MODE_MINLOT);
    }

    double tick_size = MarketInfo(Symbol(), MODE_TICKSIZE);

    if(tick_size <= 0) {
        Print("ERROR: Invalid tick size: ", tick_size);
        return MarketInfo(Symbol(), MODE_MINLOT);
    }

    double sl_ticks = sl_distance_usd / tick_size;
    double lot = risk_usd / (sl_ticks * tick_value);

    double lot_step = MarketInfo(Symbol(), MODE_LOTSTEP);
    lot = MathFloor(lot / lot_step) * lot_step;
    lot = NormalizeDouble(lot, 2);

    double min_lot = MarketInfo(Symbol(), MODE_MINLOT);
    double max_lot = MarketInfo(Symbol(), MODE_MAXLOT);

    if(lot < min_lot) lot = min_lot;
    if(lot > max_lot) lot = max_lot;
    if(lot > 10.0) lot = 10.0;

    return lot;
}

//+------------------------------------------------------------------+
//| Check Basic Filters                                              |
//+------------------------------------------------------------------+
bool PassBasicFilters()
{
    int hour = Hour();
    if(hour < Start_Hour_GMT || hour > End_Hour_GMT) {
        return false;
    }

    double spread = (Ask - Bid);
    if(spread > Max_Spread) {
        return false;
    }

    return true;
}

//+------------------------------------------------------------------+
//| Draw Dashboard                                                    |
//+------------------------------------------------------------------+
void DrawDashboard()
{
    string text = "\n╔══════════════════════════════╗\n";
    text += "║  GOLD SCALPER FTV v2.0      ║\n";
    text += "║  Accurate VIDYA + Bands     ║\n";
    text += "╚══════════════════════════════╝\n\n";

    // VIDYA Status
    double vidya_smoothed = VIDYASmoothedBuffer[0];
    double upper_band = UpperBandBuffer[0];
    double lower_band = LowerBandBuffer[0];
    bool trend_up = TrendIsUp[0];

    text += "=== INDICATORS ===\n";

    if(trend_up) {
        text += "Trend: BULLISH ↑↑\n";
    } else {
        text += "Trend: BEARISH ↓↓\n";
    }

    text += "VIDYA: " + DoubleToStr(vidya_smoothed, 2) + "\n";
    text += "Upper: " + DoubleToStr(upper_band, 2) + "\n";
    text += "Lower: " + DoubleToStr(lower_band, 2) + "\n";

    // CMO Strength
    double cmo = MathAbs(CMOBuffer[0]) * 100;
    text += "CMO: " + DoubleToStr(cmo, 1) + "%";

    if(cmo > 50) text += " 💪 STRONG\n";
    else if(cmo > 30) text += " ⚡ MEDIUM\n";
    else text += " 😴 WEAK\n";

    // Two Pole
    text += "TwoPole: " + DoubleToStr(TwoPoleBuffer[0], 2);
    if(TwoPoleBuffer[0] > TwoPoleBuffer[1])
        text += " ↗\n";
    else
        text += " ↘\n";

    // Current price
    text += "\n=== MARKET ===\n";
    text += "Price: " + DoubleToStr(Bid, 2) + "\n";

    double spread = Ask - Bid;
    text += "Spread: $" + DoubleToStr(spread, 3);
    if(spread > Max_Spread) {
        text += " ❌\n";
    } else {
        text += " ✅\n";
    }

    double atr = iATR(Symbol(), 0, 14, 0);
    text += "ATR: $" + DoubleToStr(atr, 2);
    if(atr < Min_ATR) {
        text += " ❌\n";
    } else {
        text += " ✅\n";
    }

    int hour = Hour();
    text += "Hour: " + IntegerToString(hour) + " GMT";
    if(hour >= Start_Hour_GMT && hour <= End_Hour_GMT) {
        text += " ✅\n";
    } else {
        text += " ❌\n";
    }

    // Account info
    text += "\n=== ACCOUNT ===\n";
    text += "Balance: $" + DoubleToStr(AccountBalance(), 2) + "\n";
    text += "Equity: $" + DoubleToStr(AccountEquity(), 2) + "\n";

    double profit_today = 0;

    if(OrdersTotal() > 0) {
        text += "\n=== POSITIONS ===\n";

        for(int i = 0; i < OrdersTotal(); i++) {
            if(OrderSelect(i, SELECT_BY_POS)) {
                if(OrderSymbol() == Symbol() && OrderMagicNumber() == Magic_Number) {

                    double order_profit = OrderProfit() + OrderSwap() + OrderCommission();
                    profit_today += order_profit;

                    text += "#" + IntegerToString(OrderTicket()) + " ";

                    if(OrderType() == OP_BUY) text += "BUY ";
                    else text += "SELL ";

                    text += DoubleToStr(OrderLots(), 2) + " @ ";
                    text += DoubleToStr(OrderOpenPrice(), 2) + "\n";
                    text += "P/L: $" + DoubleToStr(order_profit, 2);

                    if(order_profit > 0) text += " ✅\n";
                    else if(order_profit < 0) text += " ❌\n";
                    else text += "\n";

                    int idx = OrderTicket() % MAX_ORDERS;
                    if(orderData[idx].partial1_closed) {
                        text += "TP1: ✅ ";
                    }
                    if(orderData[idx].partial2_closed) {
                        text += "TP2: ✅";
                    }
                    text += "\n";
                }
            }
        }

        text += "\nTotal P/L: $" + DoubleToStr(profit_today, 2) + "\n";
    } else {
        text += "No open positions\n";
    }

    Comment(text);
}

//+------------------------------------------------------------------+
