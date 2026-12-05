import Foundation

/// Plain-language explanations shown behind the ⓘ buttons.
enum Explain {
    static let priceNow = """
    What 1 kWh of electricity costs you in this 15-minute slot, everything included: the electricity itself (spot price), \
    the grid company's tariff, Energinet's tariffs, elafgift, your supplier's add-on and 25 % VAT.

    1 kWh is about one dishwasher run, one hour of a small heater, or 6 km in an electric car.

    "Cheap", "Average" and "Expensive" compare this price with all known prices from now until tomorrow night: \
    the cheapest third is green, the dearest third is red.
    """

    static let priceChart = """
    Each bar is the full price of 1 kWh for one hour (or 15 minutes). Green bars are the cheapest third, red the dearest third.

    The dashed line is now. The green band is the cheapest 3 hours still ahead: the best time for the car, dryer or dishwasher.

    Prices for tomorrow are published around 13:00 every day.
    """

    static let monthBill = """
    "Used so far" is what the electricity you used this month has cost, from your meter readings (they arrive a day late).

    "Expected bill" continues your daily average to the end of the month and adds your fixed monthly fees \
    (grid subscription and supplier fee). It is an estimate; your real bill may differ a little.

    "A day vs last month" compares your average cost per day with last month's.
    """

    static let usage = """
    The big number is how much electricity you used (kWh) and what it cost (kr), for the whole period or for the bar you touch.

    "avg." is the average price you paid per kWh.

    "Cheaper/dearer than average" compares that with the price you would have paid if you had used the same amount evenly, \
    spread over every hour. Cheaper means your usage fell in cheap hours. Dearer means it fell in expensive hours.

    Bar colours show the price you paid: green cheap, red expensive.
    """

    static let breakdown = """
    Your electricity cost split into its parts:

    • Electricity: the market (spot) price of the power itself.
    • Grid & tax: your grid company's tariff, Energinet's tariffs and elafgift. The grid tariff is much higher 17–21.
    • Supplier: your electricity company's add-on per kWh.
    • Fixed fees: monthly subscriptions you pay whatever you use.

    All amounts include VAT.
    """

    static let score = """
    How well your usage is timed, from 0 to 100.

    50 means you paid the same as if you used power evenly around the clock. \
    Higher means more of your power was used in cheap hours; lower means more in expensive hours.

    Every 4 % cheaper than average adds 10 points. 70 or more is great.
    """

    static let savings = """
    Strøm+ finds the big runs in your meter data (car charging, washer, dryer, dishwasher) and works out \
    what each would have cost if it had started at the cheapest time within 12 hours.

    The difference, per month, is what you could save without using less power. \
    Cooking around dinner is left out, because it happens when you eat.

    "Always on" is shown separately: it only saves money if you find something to switch off.
    """

    static let yourDay = """
    Each bar is how much electricity you use in that hour on an average day. Its colour is the usual price at that hour.

    The red band marks the 4 dearest hours. Tall bars there cost the most; moving them is the quickest saving.
    """

    static let bigLoads = """
    Runs where you used at least 1.2 kW more than your always-on level, like charging the car or a dryer.

    "Better from" is the start time within 12 hours that would have been cheapest, and what the same run would have cost then.
    """

    static let carCharge = """
    Set the battery level the car shows now, how full you want it, and when you leave.

    Strøm+ works out the energy needed (including about 10 % lost as heat while charging), how long it takes at your \
    charging speed, and the cheapest start that is done in time, from the prices known so far.

    The price is exact for the prices known now. Tomorrow's prices come around 13:00, so check again in the afternoon.
    """

    static let carCost = """
    Charges are found in your meter data: long runs where the house uses several kW more than normal. \
    Each 15 minutes is priced at that quarter's full price, and only the extra power above your normal use is counted.

    "Driving it gives" turns the energy into km with the car's usage per 100 km. \
    The petrol comparison uses the price and litres per 100 km in Settings → Cars.
    """

    static let carSessions = """
    Each line is one charge at home: when it ran, how much energy it took from the wall, the average price you paid and what it cost.

    If the same charge would have been cheaper starting at another time within 12 hours, you see that time and the price it would have had.

    With more than one car, press and hold a charge to say which car it was.
    """

    static let trend = """
    Each bar is one day (or one week) of usage.

    Green above the line: you paid less per kWh than that day's average price.
    Red below the line: you paid more, because your usage fell in expensive hours.
    """
}
