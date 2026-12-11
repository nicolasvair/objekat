// The Arduino half of example-serial-script: a potentiometer on A0, an LED on pin 9 (PWM).
// Sends « pot <0…1023> » when the pot moves, reads « led <0…255> » and sets the LED.

void setup() {
  Serial.begin(115200);
  pinMode(9, OUTPUT);
}

int last = -100;
String line;

void loop() {
  int v = analogRead(A0);
  if (abs(v - last) > 3) { Serial.print("pot "); Serial.println(v); last = v; }
  while (Serial.available()) {
    char c = Serial.read();
    if (c == '\n') {
      if (line.startsWith("led ")) analogWrite(9, line.substring(4).toInt());
      line = "";
    } else line += c;
  }
  delay(5);
}
