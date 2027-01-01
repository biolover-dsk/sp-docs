import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'pin_lock.dart';
import 'settings.dart';
import 'theme.dart';

enum FestivalKind { newYear, republic, makar, rose, propose, chocolate, teddy, promise, hug, kiss, valentine, blackDay, holi, independence, diwali, lohri,pongal,basant,shivratri,ramNavami,guruPurnima,rakhi,janmashtami,ganesh,navratri,dussehra,karwa,christmas,teachers,children,mother,father,friendship,halloween,aprilFool,environment,gandhi,yoga,hindiDiwas,women,earth,labour,bhaiDooj,dhanteras,chhath }

class Festival {
  final FestivalKind kind; final String name, hindi, greeting, whyEn, whyHi;
  final Color primary, secondary, bg; final IconData icon;
  const Festival(this.kind,this.name,this.hindi,this.greeting,this.whyEn,this.whyHi,this.primary,this.secondary,this.bg,this.icon);
  bool get isFlag => kind==FestivalKind.republic||kind==FestivalKind.independence;
}

const _f = <FestivalKind,Festival>{
 FestivalKind.newYear: Festival(FestivalKind.newYear,'New Year','नया साल','Happy New Year! नया साल मुबारक!','1 January starts a new Gregorian calendar year; people set hopes and goals.','1 जनवरी से नया कैलेंडर वर्ष शुरू होता है; लोग नई उम्मीदें और लक्ष्य बनाते हैं.',Color(0xFF7C3AED),Color(0xFFF59E0B),Color(0xFFF3E8FF),Icons.celebration),
 FestivalKind.republic: Festival(FestivalKind.republic,'Republic Day','गणतंत्र दिवस','Happy Republic Day! गणतंत्र दिवस की शुभकामनाएँ!','On 26 January 1950 India’s Constitution came into force and India became a republic.','26 जनवरी 1950 को भारत का संविधान लागू हुआ और भारत गणतंत्र बना.',Color(0xFFFF9933),Color(0xFF138808),Color(0xFFFFF7ED),Icons.flag),
 FestivalKind.independence: Festival(FestivalKind.independence,'Independence Day','स्वतंत्रता दिवस','Happy Independence Day! स्वतंत्रता दिवस की शुभकामनाएँ!','On 15 August 1947 India became independent from British rule.','15 अगस्त 1947 को भारत ब्रिटिश शासन से स्वतंत्र हुआ.',Color(0xFFFF9933),Color(0xFF138808),Color(0xFFFFF7ED),Icons.flag),
 FestivalKind.makar: Festival(FestivalKind.makar,'Makar Sankranti','मकर संक्रांति','Happy Makar Sankranti! पतंग उड़ाओ, तिल-गुड़ खाओ!','The Sun enters Capricorn (Makara) in sidereal reckoning; harvest and kite festival, days grow longer.','सूर्य मकर राशि में प्रवेश करता है; फसल, पतंग और लंबे होते दिनों का त्योहार है.',Color(0xFFF97316),Color(0xFF0EA5E9),Color(0xFFFFF7ED),Icons.air),
 FestivalKind.rose: Festival(FestivalKind.rose,'Rose Day','रोज़ डे','Happy Rose Day!','7 February, Valentine Week begins by giving a rose as a symbol of love.','7 फरवरी, वैलेंटाइन सप्ताह गुलाब देकर प्रेम जताने से शुरू होता है.',Color(0xFFE11D48),Color(0xFFFB7185),Color(0xFFFFF1F2),Icons.local_florist),
 FestivalKind.propose: Festival(FestivalKind.propose,'Propose Day','प्रपोज़ डे','Happy Propose Day!','8 February is for expressing feelings to someone special.','8 फरवरी किसी खास से अपने मन की बात कहने का दिन है.',Color(0xFFDB2777),Color(0xFFF472B6),Color(0xFFFDF2F8),Icons.favorite),
 FestivalKind.chocolate: Festival(FestivalKind.chocolate,'Chocolate Day','चॉकलेट डे','Happy Chocolate Day!','9 February, chocolate is shared as a sweet symbol of affection.','9 फरवरी को स्नेह के मीठे प्रतीक के रूप में चॉकलेट बाँटी जाती है.',Color(0xFF92400E),Color(0xFFD97706),Color(0xFFFFFBEB),Icons.cake),
 FestivalKind.teddy: Festival(FestivalKind.teddy,'Teddy Day','टेडी डे','Happy Teddy Day!','10 February, a teddy bear is gifted as a cute symbol of care.','10 फरवरी को देखभाल के प्यारे प्रतीक के रूप में टेडी दिया जाता है.',Color(0xFFB45309),Color(0xFFF59E0B),Color(0xFFFFFBEB),Icons.toys),
 FestivalKind.promise: Festival(FestivalKind.promise,'Promise Day','प्रॉमिस डे','Happy Promise Day!','11 February is for making sincere promises in a relationship.','11 फरवरी रिश्ते में सच्चे वादे करने का दिन है.',Color(0xFF7C3AED),Color(0xFFEC4899),Color(0xFFF5F3FF),Icons.handshake),
 FestivalKind.hug: Festival(FestivalKind.hug,'Hug Day','हग डे','Happy Hug Day!','12 February celebrates the warmth and comfort of a hug.','12 फरवरी गले लगने की गर्माहट और अपनापन मनाता है.',Color(0xFFEC4899),Color(0xFFF59E0B),Color(0xFFFDF2F8),Icons.volunteer_activism),
 FestivalKind.kiss: Festival(FestivalKind.kiss,'Kiss Day','किस डे','Happy Kiss Day!','13 February is a day of affection in Valentine Week.','13 फरवरी वैलेंटाइन सप्ताह में स्नेह जताने का दिन है.',Color(0xFFE11D48),Color(0xFFFB7185),Color(0xFFFFF1F2),Icons.favorite_border),
 FestivalKind.valentine: Festival(FestivalKind.valentine,'Valentine’s Day','वैलेंटाइन डे','Happy Valentine’s Day!','14 February celebrates love and affection. In India it is also solemnly remembered as Black Day for the 2019 Pulwama martyrs.','14 फरवरी प्रेम का दिन है। भारत में यह 2019 पुलवामा शहीदों की स्मृति में ब्लैक डे के रूप में भी याद किया जाता है.',Color(0xFFE11D48),Color(0xFF7C3AED),Color(0xFFFFF1F2),Icons.favorite),
 FestivalKind.blackDay: Festival(FestivalKind.blackDay,'Black Day','ब्लैक डे','We remember. हम याद रखते हैं।','14 February is observed by many in India in memory of CRPF personnel killed in Pulwama in 2019.','14 फरवरी को भारत में कई लोग 2019 पुलवामा में शहीद CRPF जवानों को याद करते हैं.',Color(0xFF111827),Color(0xFF6B7280),Color(0xFFF3F4F6),Icons.nightlight_round),
 FestivalKind.holi: Festival(FestivalKind.holi,'Holi','होली','Happy Holi! रंगों की होली मुबारक!','Phalguna Purnima/Dhulandi: colours celebrate spring, renewal and good over evil (Holika-Prahlad).','फाल्गुन पूर्णिमा/धुलंडी: रंग वसंत, नई शुरुआत और बुराई पर अच्छाई (होलिका-प्रह्लाद) का उत्सव हैं.',Color(0xFFEC4899),Color(0xFF22C55E),Color(0xFFFDF2F8),Icons.palette),
 FestivalKind.diwali: Festival(FestivalKind.diwali,'Diwali','दीपावली','Happy Diwali! दीपावली की शुभकामनाएँ!','Kartika Amavasya: diyas celebrate light over darkness and Rama’s return to Ayodhya; Lakshmi Puja is performed.','कार्तिक अमावस्या: दीये अंधकार पर प्रकाश और राम के अयोध्या लौटने का उत्सव हैं; लक्ष्मी पूजा होती है.',Color(0xFFF59E0B),Color(0xFFDC2626),Color(0xFFFFFBEB),Icons.light_mode),
 FestivalKind.lohri: Festival(FestivalKind.lohri,'Lohri','लोहड़ी','Happy Lohri!','Harvest bonfire festival of Punjab before Makar Sankranti.','मकर संक्रांति से पहले पंजाब का फसल और अलाव त्योहार.',Color(0xfff97316),Color(0xffdc2626),Color(0xFFFFF7ED),Icons.local_fire_department),
 FestivalKind.pongal: Festival(FestivalKind.pongal,'Pongal','पोंगल','Happy Pongal!','Tamil harvest thanksgiving to Sun and nature.','सूर्य और प्रकृति को धन्यवाद देने का तमिल फसल त्योहार.',Color(0xff16a34a),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.agriculture),
 FestivalKind.basant: Festival(FestivalKind.basant,'Basant Panchami','बसंत पंचमी','Happy Basant Panchami!','Spring, Goddess Saraswati, knowledge and yellow colour.','वसंत, देवी सरस्वती, विद्या और पीले रंग का दिन.',Color(0xfffacc15),Color(0xfff97316),Color(0xFFFFF7ED),Icons.menu_book),
 FestivalKind.shivratri: Festival(FestivalKind.shivratri,'Maha Shivratri','महा शिवरात्रि','Har Har Mahadev!','Night of Lord Shiva, fasting and meditation.','भगवान शिव की रात्रि, व्रत और ध्यान का दिन.',Color(0xff334155),Color(0xff38bdf8),Color(0xFFFFF7ED),Icons.nightlight),
 FestivalKind.ramNavami: Festival(FestivalKind.ramNavami,'Ram Navami','राम नवमी','Jai Shri Ram!','Birth of Lord Rama, symbol of dharma and compassion.','भगवान राम का जन्मदिन, धर्म और करुणा का प्रतीक.',Color(0xfff97316),Color(0xffdc2626),Color(0xFFFFF7ED),Icons.temple_hindu),
 FestivalKind.guruPurnima: Festival(FestivalKind.guruPurnima,'Guru Purnima','गुरु पूर्णिमा','Happy Guru Purnima!','Honouring gurus/teachers who remove darkness of ignorance.','अज्ञान का अंधकार दूर करने वाले गुरु का सम्मान.',Color(0xffd97706),Color(0xff7c3aed),Color(0xFFFFF7ED),Icons.school),
 FestivalKind.rakhi: Festival(FestivalKind.rakhi,'Raksha Bandhan','रक्षा बंधन','Happy Raksha Bandhan!','Sister ties rakhi; brother promises protection and love.','बहन राखी बाँधती है; भाई रक्षा और प्रेम का वचन देता है.',Color(0xffec4899),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.favorite),
 FestivalKind.janmashtami: Festival(FestivalKind.janmashtami,'Janmashtami','जन्माष्टमी','Jai Shri Krishna!','Birth of Lord Krishna at midnight.','मध्यरात्रि में भगवान कृष्ण का जन्मोत्सव.',Color(0xff2563eb),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.temple_hindu),
 FestivalKind.ganesh: Festival(FestivalKind.ganesh,'Ganesh Chaturthi','गणेश चतुर्थी','Ganpati Bappa Morya!','Lord Ganesha, remover of obstacles, is welcomed home.','विघ्नहर्ता गणेश जी का घर में स्वागत.',Color(0xfff97316),Color(0xffec4899),Color(0xFFFFF7ED),Icons.temple_hindu),
 FestivalKind.navratri: Festival(FestivalKind.navratri,'Navratri','नवरात्रि','Jai Mata Di!','Nine nights honouring Goddess Durga’s nine forms.','देवी दुर्गा के नौ स्वरूपों की नौ रातें.',Color(0xffdc2626),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.auto_awesome),
 FestivalKind.dussehra: Festival(FestivalKind.dussehra,'Dussehra','दशहरा','Happy Dussehra!','Victory of Rama over Ravana: good over evil.','राम की रावण पर विजय: बुराई पर अच्छाई.',Color(0xffea580c),Color(0xff7c2d12),Color(0xFFFFF7ED),Icons.local_fire_department),
 FestivalKind.karwa: Festival(FestivalKind.karwa,'Karwa Chauth','करवा चौथ','Happy Karwa Chauth!','Fast for spouse’s long life, broken after moonrise.','पति की लंबी उम्र के लिए व्रत, चाँद देखकर खोला जाता है.',Color(0xffbe123c),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.nightlight_round),
 FestivalKind.christmas: Festival(FestivalKind.christmas,'Christmas','क्रिसमस','Merry Christmas!','25 December celebrates birth of Jesus Christ; giving and joy.','25 दिसंबर ईसा मसीह के जन्म, देने और खुशी का दिन.',Color(0xff16a34a),Color(0xffdc2626),Color(0xFFFFF7ED),Icons.park),
 FestivalKind.teachers: Festival(FestivalKind.teachers,'Teachers’ Day','शिक्षक दिवस','Happy Teachers’ Day!','5 September, Dr Sarvepalli Radhakrishnan’s birthday; honour teachers.','5 सितंबर, डॉ. राधाकृष्णन जन्मदिन; शिक्षकों का सम्मान.',Color(0xff2563eb),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.school),
 FestivalKind.children: Festival(FestivalKind.children,'Children’s Day','बाल दिवस','Happy Children’s Day!','14 November, Nehru’s birthday; celebrate children.','14 नवंबर, नेहरू जन्मदिन; बच्चों का उत्सव.',Color(0xff06b6d4),Color(0xffec4899),Color(0xFFFFF7ED),Icons.child_care),
 FestivalKind.mother: Festival(FestivalKind.mother,'Mother’s Day','मदर्स डे','Happy Mother’s Day!','Second Sunday of May honours mothers.','मई का दूसरा रविवार माँ के सम्मान का दिन.',Color(0xffec4899),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.favorite),
 FestivalKind.father: Festival(FestivalKind.father,'Father’s Day','फादर्स डे','Happy Father’s Day!','Third Sunday of June honours fathers.','जून का तीसरा रविवार पिता के सम्मान का दिन.',Color(0xff2563eb),Color(0xff0ea5e9),Color(0xFFFFF7ED),Icons.family_restroom),
 FestivalKind.friendship: Festival(FestivalKind.friendship,'Friendship Day','फ्रेंडशिप डे','Happy Friendship Day!','First Sunday of August celebrates friends.','अगस्त का पहला रविवार दोस्तों का दिन.',Color(0xfff59e0b),Color(0xffec4899),Color(0xFFFFF7ED),Icons.people),
 FestivalKind.halloween: Festival(FestivalKind.halloween,'Halloween','हैलोवीन','Happy Halloween!','31 October costumes, pumpkins and spooky fun.','31 अक्टूबर वेशभूषा, कद्दू और डरावनी मस्ती.',Color(0xff7c2d12),Color(0xfff97316),Color(0xFFFFF7ED),Icons.nightlight),
 FestivalKind.aprilFool: Festival(FestivalKind.aprilFool,'April Fool’s Day','अप्रैल फूल','April Fool! हल्की मस्ती!','1 April harmless jokes and pranks.','1 अप्रैल हानिरहित मज़ाक का दिन.',Color(0xff06b6d4),Color(0xfffacc15),Color(0xFFFFF7ED),Icons.sentiment_very_satisfied),
 FestivalKind.environment: Festival(FestivalKind.environment,'World Environment Day','पर्यावरण दिवस','Save Environment! पेड़ लगाओ!','5 June action for nature, trees and clean air/water.','5 जून प्रकृति, पेड़, स्वच्छ हवा-पानी के लिए कार्य.',Color(0xff16a34a),Color(0xff06b6d4),Color(0xFFFFF7ED),Icons.eco),
 FestivalKind.gandhi: Festival(FestivalKind.gandhi,'Gandhi Jayanti','गांधी जयंती','Happy Gandhi Jayanti!','2 October, Mahatma Gandhi: truth and non-violence.','2 अक्टूबर महात्मा गांधी: सत्य और अहिंसा.',Color(0xff138808),Color(0xffff9933),Color(0xFFFFF7ED),Icons.spa),
 FestivalKind.yoga: Festival(FestivalKind.yoga,'International Yoga Day','योग दिवस','Happy Yoga Day! योग करो, स्वस्थ रहो!','21 June yoga for body, breath and mind.','21 जून शरीर, श्वास और मन के लिए योग.',Color(0xff0891b2),Color(0xff22c55e),Color(0xFFFFF7ED),Icons.self_improvement),
 FestivalKind.hindiDiwas: Festival(FestivalKind.hindiDiwas,'Hindi Diwas','हिंदी दिवस','हिंदी दिवस की शुभकामनाएँ!','14 September celebrates Hindi language.','14 सितंबर हिंदी भाषा का उत्सव.',Color(0xfff97316),Color(0xff2563eb),Color(0xFFFFF7ED),Icons.translate),
 FestivalKind.women: Festival(FestivalKind.women,'Women’s Day','महिला दिवस','Happy Women’s Day!','8 March honours women’s rights and achievements.','8 मार्च महिलाओं के अधिकार और उपलब्धियों का सम्मान.',Color(0xffdb2777),Color(0xff7c3aed),Color(0xFFFFF7ED),Icons.woman),
 FestivalKind.earth: Festival(FestivalKind.earth,'Earth Day','पृथ्वी दिवस','Happy Earth Day!','22 April protect our planet.','22 अप्रैल हमारी पृथ्वी की रक्षा.',Color(0xff16a34a),Color(0xff2563eb),Color(0xFFFFF7ED),Icons.public),
 FestivalKind.labour: Festival(FestivalKind.labour,'Labour Day','मज़दूर दिवस','Happy Labour Day!','1 May honours workers’ rights and dignity.','1 मई श्रमिकों के अधिकार और सम्मान.',Color(0xffdc2626),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.construction),
 FestivalKind.bhaiDooj: Festival(FestivalKind.bhaiDooj,'Bhai Dooj','भाई दूज','Happy Bhai Dooj!','Sister prays for brother’s long life after Diwali.','दीवाली के बाद बहन भाई की लंबी उम्र की कामना करती है.',Color(0xffec4899),Color(0xfff59e0b),Color(0xFFFFF7ED),Icons.favorite),
 FestivalKind.dhanteras: Festival(FestivalKind.dhanteras,'Dhanteras','धनतेरस','Happy Dhanteras!','Two days before Diwali: health, wealth and Goddess Lakshmi/Dhanvantari.','दीवाली से दो दिन पहले स्वास्थ्य, धन, लक्ष्मी/धन्वंतरि पूजा.',Color(0xfff59e0b),Color(0xff16a34a),Color(0xFFFFF7ED),Icons.savings),
 FestivalKind.chhath: Festival(FestivalKind.chhath,'Chhath Puja','छठ पूजा','Happy Chhath Puja!','Sun worship and gratitude, especially Bihar/UP.','सूर्य पूजा और कृतज्ञता, विशेषकर बिहार/यूपी.',Color(0xfff97316),Color(0xfffacc15),Color(0xFFFFF7ED),Icons.wb_sunny),
};

// Panchang dates (New Delhi reckoning, checked 2026-2035). Beyond table,
// estimate by shifting ~ -11/+19 days (lunar year) — labelled approx in UI.
const _holi = {2026:(3,4),2027:(3,22),2028:(3,11),2029:(3,1),2030:(3,20),2031:(3,9),2032:(3,27),2033:(3,16),2034:(3,5),2035:(3,24)};
const _diwali = {2026:(11,8),2027:(10,29),2028:(10,17),2029:(11,5),2030:(10,26),2031:(11,14),2032:(11,2),2033:(10,22),2034:(11,10),2035:(10,30)};
const _makar = {2026:(1,14),2027:(1,15),2028:(1,15),2029:(1,14),2030:(1,14)};

(int,int) _lunar(Map<int,(int,int)> t,int y){
  if(t.containsKey(y)) return t[y]!;
  var (m,d)=t[2035]!; var yy=2035;
  while(yy<y){ yy++; d-=11; if(d<1){d+=30;m--;} if(m<2){m+=1;d+=19;} }
  return (m,d);
}

Festival? festivalFor(DateTime now){
  final m=now.month,d=now.day,y=now.year;
  final fixed=< (int,int),FestivalKind>{(1,1):FestivalKind.newYear,(1,26):FestivalKind.republic,(2,7):FestivalKind.rose,(2,8):FestivalKind.propose,(2,9):FestivalKind.chocolate,(2,10):FestivalKind.teddy,(2,11):FestivalKind.promise,(2,12):FestivalKind.hug,(2,13):FestivalKind.kiss,(2,14):FestivalKind.blackDay,(8,15):FestivalKind.independence,(1,13):FestivalKind.lohri,(1,14):FestivalKind.pongal,(4,1):FestivalKind.aprilFool,(5,1):FestivalKind.labour,(6,5):FestivalKind.environment,(6,21):FestivalKind.yoga,(9,5):FestivalKind.teachers,(9,14):FestivalKind.hindiDiwas,(10,2):FestivalKind.gandhi,(10,31):FestivalKind.halloween,(11,14):FestivalKind.children,(12,25):FestivalKind.christmas,(3,8):FestivalKind.women,(4,22):FestivalKind.earth};
  if((m,d)==(_makar[y]??(1,14))) return _f[FestivalKind.makar];
  if(fixed.containsKey((m,d))) return _f[fixed[(m,d)]];
  if((m,d)==_lunar(_holi,y)) return _f[FestivalKind.holi];
  if((m,d)==_lunar(_diwali,y)) return _f[FestivalKind.diwali];
  DateTime dt((int,int) x)=>DateTime(y,x.$1,x.$2);
  bool rel((int,int) base,int days)=>DateTime(y,m,d)==dt(base).add(Duration(days:days));
  final holi=_lunar(_holi,y), diwali=_lunar(_diwali,y);
  // Rakhi anchor 2027-08-17, lunar shift
  var rakhi=DateTime(2027,8,17); while(rakhi.year<y){rakhi=rakhi.add(const Duration(days:354)); if(rakhi.year<y-0 && rakhi.month<7) rakhi=rakhi.add(const Duration(days:30));}
  bool relD(DateTime base,int days)=>DateTime(y,m,d)==base.add(Duration(days:days));
  if(rel(holi,-39)) return _f[FestivalKind.basant];
  if(rel(holi,-16)) return _f[FestivalKind.shivratri];
  if(rel(holi,24)) return _f[FestivalKind.ramNavami];
  if(relD(rakhi,-28)) return _f[FestivalKind.guruPurnima];
  if(relD(rakhi,0)) return _f[FestivalKind.rakhi];
  if(relD(rakhi,8)) return _f[FestivalKind.janmashtami];
  if(relD(rakhi,18)) return _f[FestivalKind.ganesh];
  for(var i=29;i>=21;i--) if(rel(diwali,-i)) return _f[FestivalKind.navratri];
  if(rel(diwali,-20)) return _f[FestivalKind.dussehra];
  if(rel(diwali,-11)) return _f[FestivalKind.karwa];
  if(rel(diwali,-2)) return _f[FestivalKind.dhanteras];
  if(rel(diwali,2)) return _f[FestivalKind.bhaiDooj];
  if(rel(diwali,6)) return _f[FestivalKind.chhath];
  // nth weekday: Mother 2nd Sun May, Father 3rd Sun Jun, Friendship 1st Sun Aug
  bool nth(int month,int weekday,int n){var first=DateTime(y,month,1);var offset=(weekday-first.weekday+7)%7;return m==month&&d==1+offset+(n-1)*7;}
  if(nth(5,DateTime.sunday,2)) return _f[FestivalKind.mother];
  if(nth(6,DateTime.sunday,3)) return _f[FestivalKind.father];
  if(nth(8,DateTime.sunday,1)) return _f[FestivalKind.friendship];
  return null;
}
/// One-time preview chosen in Settings. Session only (never saved):
/// closing and reopening the app returns to the real date's theme.
final festivalPreview = ValueNotifier<FestivalKind?>(null);

Festival? activeFestival(){
  final preview=festivalPreview.value;
  if(preview!=null) return _f[preview];
  if(!AppSettings.festivalOn.value) return null;
  return festivalFor(DateTime.now());
}
List<Festival> get allFestivals=>_f.values.toList();

/// True only on the Reader tab/page. Festival decoration stays on the
/// side walls everywhere; at most two tiny motifs may drift near the
/// centre, and only while this is true. All other pages: sides only.
final festivalCentreAllowed = ValueNotifier<bool>(true);

ThemeData festivalTheme(ThemeData base,Festival? f){
  if(f==null) return base;
  final dark=base.brightness==Brightness.dark;
  final surface=dark?Color.alphaBlend(f.primary.withValues(alpha:0.16),base.colorScheme.surface)
      :Color.alphaBlend(f.primary.withValues(alpha:0.07),Colors.white);
  return base.copyWith(
    scaffoldBackgroundColor: dark?Color.alphaBlend(f.primary.withValues(alpha:0.10),base.scaffoldBackgroundColor):f.bg,
    colorScheme: base.colorScheme.copyWith(primary:f.primary,secondary:f.secondary,
      surface:surface,primaryContainer:Color.alphaBlend(f.primary.withValues(alpha:0.18),surface),
      secondaryContainer:Color.alphaBlend(f.secondary.withValues(alpha:0.18),surface)),
    appBarTheme: base.appBarTheme.copyWith(backgroundColor:dark?surface:f.bg,foregroundColor:f.primary),
    cardTheme: base.cardTheme.copyWith(color:surface,
      shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(20),
        side:BorderSide(color:f.primary.withValues(alpha:0.22)))),
    navigationBarTheme: base.navigationBarTheme.copyWith(backgroundColor:surface,
      indicatorColor:f.primary.withValues(alpha:0.22)),
    floatingActionButtonTheme: base.floatingActionButtonTheme.copyWith(backgroundColor:f.primary,foregroundColor:Colors.white),
    chipTheme: base.chipTheme.copyWith(backgroundColor:f.primary.withValues(alpha:0.12),
      selectedColor:f.primary.withValues(alpha:0.28),side:BorderSide(color:f.primary.withValues(alpha:0.3))),
    dividerColor: f.primary.withValues(alpha:0.18),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(backgroundColor:f.primary,foregroundColor:Colors.white,minimumSize:const Size.fromHeight(52),shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(16)))),
  );
}

class FestivalGate extends StatefulWidget{
  final Widget child; const FestivalGate({super.key,required this.child});
  @override State<FestivalGate> createState()=>_FestivalGateState();
}
class _FestivalGateState extends State<FestivalGate>{
  @override void initState(){super.initState(); WidgetsBinding.instance.addPostFrameCallback((_)=>_maybePopup());}
  Future<void> _maybePopup() async {
    await Future<void>.delayed(const Duration(milliseconds:900));
    final f=activeFestival(); if(!mounted||f==null) return;
    final p=await SharedPreferences.getInstance();
    final today=DateTime.now(); final key='festival_popup_${today.year}-${today.month}-${today.day}_${f.kind.name}';
    if(p.getBool(key)==true) return;
    await p.setBool(key,true);
    if(mounted) showFestivalPopup(context,f);
  }
  @override Widget build(BuildContext context){
    return ValueListenableBuilder<bool>(valueListenable:AppSettings.festivalOn,builder:(_,__,___)=>
      ValueListenableBuilder<FestivalKind?>(valueListenable:festivalPreview,builder:(_,___,____)=>
      ValueListenableBuilder<bool>(valueListenable:festivalCentreAllowed,builder:(_,centre,__){
      final f=activeFestival();
      return Stack(children:[widget.child,
        if(f!=null) Positioned.fill(child:IgnorePointer(child:_LiveFestivalTheme(f,allowCentre:centre))),
        if(f!=null) Positioned(left:14,bottom:92,child:SafeArea(child:FloatingActionButton.small(
          heroTag:'festivalHelp',backgroundColor:f.primary,foregroundColor:Colors.white,
          tooltip:'${f.name} — kya hai, kyu manaya jata hai?',
          onPressed:()=>showFestivalDetails(context,f),
          child:const Text('?',style:TextStyle(fontSize:22,fontWeight:FontWeight.w900))))),
      ]);
    })));
  }
}

/// Decoration overlay for a pushed reader page: side walls plus at
/// most two tiny centre motifs. Touch passes through.
class FestivalReaderDecoration extends StatelessWidget{
  const FestivalReaderDecoration({super.key});
  @override Widget build(BuildContext context)=>
    ValueListenableBuilder<bool>(valueListenable:AppSettings.festivalOn,builder:(_,__,___)=>
    ValueListenableBuilder<FestivalKind?>(valueListenable:festivalPreview,builder:(_,___,____){
      final f=activeFestival();
      if(f==null) return const SizedBox.shrink();
      return IgnorePointer(child:_LiveFestivalTheme(f,allowCentre:true));
    }));
}

/// Live festival decoration kept on the side walls only (left/right
/// edges): garland dots and the festival's animated motifs travel up
/// or down the walls, never across the middle. Only on the reader
/// page may two tiny motifs drift near the centre. Touch passes
/// through; next day it is gone automatically.
class _LiveFestivalTheme extends StatefulWidget{
  final Festival f; final bool allowCentre;
  const _LiveFestivalTheme(this.f,{this.allowCentre=false});
  @override State<_LiveFestivalTheme> createState()=>_LiveFestivalThemeState();
}
class _LiveFestivalThemeState extends State<_LiveFestivalTheme> with SingleTickerProviderStateMixin{
  late final AnimationController _c=AnimationController(vsync:this,duration:const Duration(seconds:12));
  @override void initState(){super.initState(); if(AppSettings.animationOn.value) _c.repeat();}
  @override void dispose(){_c.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>AnimatedBuilder(animation:_c,
    builder:(_,__)=>CustomPaint(painter:_LiveThemePainter(widget.f,_c.value,allowCentre:widget.allowCentre),size:Size.infinite));
}
class _LiveThemePainter extends CustomPainter{
  final Festival f; final double t; final bool allowCentre;
  _LiveThemePainter(this.f,this.t,{this.allowCentre=false});
  @override void paint(Canvas c,Size s){
    final cols=f.isFlag?const[Color(0xFFFF9933),Colors.white,Color(0xFF138808)]
        :[f.primary,f.secondary,Colors.amber];
    // Side-wall colour wash only: narrow gradient strips hugging the
    // left and right edges. Nothing is painted across the centre.
    const wall=30.0;
    c.drawRect(const Rect.fromLTWH(0,0,wall,double.infinity),Paint()..shader=LinearGradient(
      colors:[f.primary.withValues(alpha:0.16),f.primary.withValues(alpha:0.0)],
    ).createShader(Rect.fromLTWH(0,0,wall,s.height)));
    c.drawRect(Rect.fromLTWH(s.width-wall,0,wall,s.height),Paint()..shader=LinearGradient(
      colors:[f.secondary.withValues(alpha:0.0),f.secondary.withValues(alpha:0.16)],
    ).createShader(Rect.fromLTWH(s.width-wall,0,wall,s.height)));
    // Garland dots running down both side walls.
    final dots=(s.height/46).ceil();
    for(var i=0;i<dots;i++){
      final y=(i+0.5)*s.height/dots;
      final sway=math.sin(t*math.pi*2+i)*1.6;
      c.drawCircle(Offset(9+sway,y),3.6,Paint()..color=cols[i%3].withValues(alpha:0.7));
      c.drawCircle(Offset(s.width-9-sway,y+14),3.6,Paint()..color=cols[(i+1)%3].withValues(alpha:0.7));
    }
    // Animated motifs travel along the side walls only (alternating
    // left/right, x kept within ~20px of an edge).
    final rnd=math.Random(f.kind.index*31+7);
    for(var i=0;i<14;i++){
      final left=i.isEven;
      final speed=0.30+rnd.nextDouble()*0.45;
      final prog=(rnd.nextDouble()+t*speed)%1.0;
      final rising=_rising(f.kind);
      final y=rising? s.height+30-prog*(s.height+70) : -24+prog*(s.height+56);
      final inset=15+rnd.nextDouble()*7+math.sin((t*3+i)*math.pi)*2.5;
      final x=left? inset : s.width-inset;
      _motif(c,f,x,y,5.5+rnd.nextDouble()*4.5,cols[i%3],t,i);
    }
    // Reader page only: at most two tiny, faint motifs near centre.
    if(allowCentre){
      for(var i=0;i<2;i++){
        final prog=(0.22+i*0.48+t*0.05)%1.0;
        final y=_rising(f.kind)? s.height*(1-prog) : s.height*prog;
        final x=s.width*(i==0?0.40:0.60)+math.sin((t*2+i)*math.pi)*8;
        _motif(c,f,x,y,3.2,cols[i%3].withValues(alpha:0.5),t,40+i);
      }
    }
  }
  bool _rising(FestivalKind k)=>const{FestivalKind.newYear,FestivalKind.children,
    FestivalKind.diwali,FestivalKind.dhanteras,FestivalKind.lohri,FestivalKind.holi,
    FestivalKind.valentine,FestivalKind.hug,FestivalKind.kiss,FestivalKind.mother,
    FestivalKind.friendship,FestivalKind.makar}.contains(k);
  @override bool shouldRepaint(covariant _LiveThemePainter old)=>old.t!=t||old.f!=f||old.allowCentre!=allowCentre;
}

void _motif(Canvas c,Festival f,double x,double y,double r,Color col,double t,int i){
  final p=Paint()..color=col.withValues(alpha:0.55);
  switch(f.kind){
    case FestivalKind.newYear: case FestivalKind.children:
      _drawBalloon(c,x,y,r+5,col.withValues(alpha:0.8)); break;
    case FestivalKind.makar: // kite
      final path=Path()..moveTo(x,y-r*1.4)..lineTo(x+r,y)..lineTo(x,y+r*1.6)..lineTo(x-r,y)..close();
      c.drawPath(path,p);
      c.drawLine(Offset(x,y+r*1.6),Offset(x+6,y+r*3),p..style=PaintingStyle.stroke..strokeWidth=1.2); break;
    case FestivalKind.diwali: case FestivalKind.dhanteras: case FestivalKind.bhaiDooj:
    case FestivalKind.lohri: case FestivalKind.chhath: // diya / flame
      final bowl=Path()..moveTo(x-r*1.3,y)..quadraticBezierTo(x,y+r*1.5,x+r*1.3,y)..close();
      c.drawPath(bowl,Paint()..color=const Color(0xFF92400E).withValues(alpha:0.7));
      final flick=1+math.sin(t*math.pi*8+i)*0.18;
      c.drawOval(Rect.fromCenter(center:Offset(x,y-r*0.55*flick),width:r*0.75,height:r*1.5*flick),
        Paint()..color=Colors.amber.withValues(alpha:0.9));
      c.drawCircle(Offset(x,y-r*0.4),r*0.28,Paint()..color=Colors.orange.withValues(alpha:0.95)); break;
    case FestivalKind.holi: // gulal splash
      for(var j=0;j<6;j++){final a=j*math.pi/3+t*2;
        c.drawCircle(Offset(x+math.cos(a)*r*0.8,y+math.sin(a)*r*0.8),r*0.42,p);}
      c.drawCircle(Offset(x,y),r*0.55,p); break;
    case FestivalKind.valentine: case FestivalKind.rose: case FestivalKind.propose:
    case FestivalKind.promise: case FestivalKind.hug: case FestivalKind.kiss:
    case FestivalKind.mother: // heart
      c.drawCircle(Offset(x-r*0.45,y-r*0.2),r*0.55,p);
      c.drawCircle(Offset(x+r*0.45,y-r*0.2),r*0.55,p);
      final path=Path()..moveTo(x-r,y)..lineTo(x,y+r*1.3)..lineTo(x+r,y)..close();c.drawPath(path,p); break;
    case FestivalKind.christmas: // snowflake
      final sp=Paint()..color=Colors.lightBlue.withValues(alpha:0.8)..strokeWidth=1.6;
      for(var j=0;j<3;j++){final a=j*math.pi/3+t;
        c.drawLine(Offset(x-math.cos(a)*r,y-math.sin(a)*r),Offset(x+math.cos(a)*r,y+math.sin(a)*r),sp);} break;
    case FestivalKind.environment: case FestivalKind.earth: // leaf
      c.save();c.translate(x,y);c.rotate(t*4+i);
      c.drawOval(Rect.fromCenter(center:Offset.zero,width:r*0.9,height:r*1.8),p);
      c.drawLine(Offset(0,-r*0.9),Offset(0,r*0.9),Paint()..color=Colors.green.shade800.withValues(alpha:0.6)..strokeWidth=1.2);
      c.restore(); break;
    case FestivalKind.karwa: case FestivalKind.guruPurnima: case FestivalKind.shivratri:
    case FestivalKind.blackDay: // moon
      c.drawCircle(Offset(x,y),r,Paint()..color=Colors.amber.withValues(alpha:0.75));
      c.drawCircle(Offset(x+r*0.45,y-r*0.25),r*0.85,Paint()..color=Colors.white.withValues(alpha:0.35)); break;
    case FestivalKind.republic: case FestivalKind.independence: case FestivalKind.gandhi:
      // tricolour petal
      c.save();c.translate(x,y);c.rotate(t*5+i);
      c.drawRect(Rect.fromLTWH(-r,-r*0.45,r*2,r*0.3),Paint()..color=const Color(0xFFFF9933).withValues(alpha:0.8));
      c.drawRect(Rect.fromLTWH(-r,-r*0.15,r*2,r*0.3),Paint()..color=Colors.white.withValues(alpha:0.9));
      c.drawRect(Rect.fromLTWH(-r,r*0.15,r*2,r*0.3),Paint()..color=const Color(0xFF138808).withValues(alpha:0.8));
      c.restore(); break;
    case FestivalKind.janmashtami: // morpankh (peacock feather)
      c.save();c.translate(x,y);c.rotate(math.sin(t*4+i)*0.4);
      c.drawOval(Rect.fromCenter(center:Offset.zero,width:r*1.1,height:r*2.2),Paint()..color=Colors.teal.withValues(alpha:0.65));
      c.drawCircle(Offset(0,-r*0.35),r*0.42,Paint()..color=Colors.blue.withValues(alpha:0.8));
      c.drawCircle(Offset(0,-r*0.35),r*0.2,Paint()..color=Colors.amber.withValues(alpha:0.9));
      c.restore(); break;
    case FestivalKind.ganesh: // modak
      final path=Path()..moveTo(x,y-r*1.3)..quadraticBezierTo(x+r,y-r*0.2,x+r*0.8,y+r*0.9)
        ..quadraticBezierTo(x,y+r*1.3,x-r*0.8,y+r*0.9)..quadraticBezierTo(x-r,y-r*0.2,x,y-r*1.3)..close();
      c.drawPath(path,Paint()..color=Colors.orange.withValues(alpha:0.75)); break;
    case FestivalKind.navratri: // dandiya sticks
      final sp=Paint()..color=col.withValues(alpha:0.85)..strokeWidth=3..strokeCap=StrokeCap.round;
      final a=t*math.pi*2+i;
      c.drawLine(Offset(x-math.cos(a)*r,y-math.sin(a)*r),Offset(x+math.cos(a)*r,y+math.sin(a)*r),sp);
      c.drawLine(Offset(x-math.cos(a+1.2)*r,y-math.sin(a+1.2)*r),Offset(x+math.cos(a+1.2)*r,y+math.sin(a+1.2)*r),
        Paint()..color=f.secondary.withValues(alpha:0.85)..strokeWidth=3..strokeCap=StrokeCap.round); break;
    case FestivalKind.dussehra: // arrow
      final ap=Paint()..color=Colors.amber.withValues(alpha:0.9)..strokeWidth=2.2;
      c.drawLine(Offset(x-r*1.6,y+r*0.6),Offset(x+r*1.6,y-r*0.6),ap);
      final head=Path()..moveTo(x+r*1.6,y-r*0.6)..lineTo(x+r*0.9,y-r*0.65)..lineTo(x+r*1.45,y)..close();
      c.drawPath(head,Paint()..color=Colors.amber.withValues(alpha:0.9)); break;
    case FestivalKind.rakhi: // rakhi medallion + thread
      c.drawLine(Offset(x-r*2,y),Offset(x+r*2,y),Paint()..color=Colors.red.withValues(alpha:0.7)..strokeWidth=2);
      c.drawCircle(Offset(x,y),r*0.75,Paint()..color=Colors.amber.withValues(alpha:0.9));
      c.drawCircle(Offset(x,y),r*0.4,Paint()..color=Colors.pink.withValues(alpha:0.9)); break;
    case FestivalKind.pongal: // matka pot
      c.drawOval(Rect.fromCenter(center:Offset(x,y+r*0.3),width:r*1.7,height:r*1.6),
        Paint()..color=const Color(0xFF92400E).withValues(alpha:0.8));
      c.drawRect(Rect.fromCenter(center:Offset(x,y-r*0.55),width:r*1.1,height:r*0.4),
        Paint()..color=const Color(0xFFB45309).withValues(alpha:0.85));
      c.drawCircle(Offset(x,y-r*0.95),r*0.35,Paint()..color=Colors.white.withValues(alpha:0.85)); break;
    case FestivalKind.halloween: // pumpkin
      c.drawOval(Rect.fromCenter(center:Offset(x,y),width:r*1.9,height:r*1.6),
        Paint()..color=Colors.deepOrange.withValues(alpha:0.85));
      c.drawRect(Rect.fromCenter(center:Offset(x,y-r*0.95),width:r*0.35,height:r*0.5),
        Paint()..color=Colors.green.withValues(alpha:0.85));
      c.drawCircle(Offset(x-r*0.4,y-r*0.15),r*0.16,Paint()..color=Colors.black.withValues(alpha:0.8));
      c.drawCircle(Offset(x+r*0.4,y-r*0.15),r*0.16,Paint()..color=Colors.black.withValues(alpha:0.8)); break;
    case FestivalKind.teachers: case FestivalKind.hindiDiwas: // book
      c.drawRect(Rect.fromCenter(center:Offset(x,y),width:r*1.7,height:r*2.1),p);
      c.drawLine(Offset(x,y-r*1.05),Offset(x,y+r*1.05),Paint()..color=Colors.white.withValues(alpha:0.85)..strokeWidth=2); break;
    case FestivalKind.teddy: // teddy face
      c.drawCircle(Offset(x-r*0.65,y-r*0.65),r*0.42,p);
      c.drawCircle(Offset(x+r*0.65,y-r*0.65),r*0.42,p);
      c.drawCircle(Offset(x,y),r*0.85,p);
      c.drawOval(Rect.fromCenter(center:Offset(x,y+r*0.3),width:r*0.8,height:r*0.55),
        Paint()..color=Colors.white.withValues(alpha:0.75)); break;
    case FestivalKind.chocolate: // chocolate bar
      c.drawRRect(RRect.fromRectAndRadius(Rect.fromCenter(center:Offset(x,y),width:r*1.5,height:r*2.1),const Radius.circular(4)),
        Paint()..color=const Color(0xFF78350F).withValues(alpha:0.85));
      c.drawLine(Offset(x-r*0.75,y),Offset(x+r*0.75,y),Paint()..color=Colors.white.withValues(alpha:0.5)..strokeWidth=1.5); break;
    default: // petals / sparkles for the rest
      c.save();c.translate(x,y);c.rotate(t*5+i);
      for(var j=0;j<5;j++){final a=j*math.pi*2/5;
        c.drawOval(Rect.fromCenter(center:Offset(math.cos(a)*r*0.6,math.sin(a)*r*0.6),width:r*0.7,height:r*1.1),p);}
      c.drawCircle(Offset.zero,r*0.35,Paint()..color=Colors.amber.withValues(alpha:0.8));
      c.restore();
  }
}

void showFestivalPopup(BuildContext context,Festival f){
  showDialog<void>(context:context,builder:(ctx)=>Dialog(shape:RoundedRectangleBorder(borderRadius:BorderRadius.circular(28)),
    child:ClipRRect(borderRadius:BorderRadius.circular(28),child:Stack(children:[
      Positioned.fill(child:IgnorePointer(child:_Particles(f))),
      Padding(padding:const EdgeInsets.all(24),child:Column(mainAxisSize:MainAxisSize.min,children:[
        if(f.isFlag) const _IndianFlag(height:110) else Icon(f.icon,size:72,color:f.primary),
        const SizedBox(height:14),
        Text(f.greeting,textAlign:TextAlign.center,style:TextStyle(fontSize:24,fontWeight:FontWeight.w900,color:f.primary,fontFamilyFallback:kFontFallback)),
        const SizedBox(height:8),
        Text('${f.name} · ${f.hindi}',style:const TextStyle(color:kMuted,fontWeight:FontWeight.w700,fontFamilyFallback:kFontFallback)),
        const SizedBox(height:18),
        Row(children:[Expanded(child:OutlinedButton(onPressed:(){Navigator.pop(ctx);showFestivalDetails(context,f);},child:const Text('? Details'))),
          const SizedBox(width:10),
          Expanded(child:FilledButton(onPressed:()=>Navigator.pop(ctx),child:const Text('Shukriya!')))]),
      ])),
    ]))));
}

void showFestivalDetails(BuildContext context,Festival f){
  showModalBottomSheet<void>(context:context,showDragHandle:true,builder:(ctx)=>Padding(
    padding:const EdgeInsets.fromLTRB(22,4,22,28),
    child:Column(mainAxisSize:MainAxisSize.min,crossAxisAlignment:CrossAxisAlignment.start,children:[
      Row(children:[Icon(f.icon,color:f.primary,size:34),const SizedBox(width:10),
        Expanded(child:Text('${f.name} · ${f.hindi}',style:const TextStyle(fontSize:22,fontWeight:FontWeight.w900,color:kInk,fontFamilyFallback:kFontFallback)))]),
      const SizedBox(height:12),
      Text(f.whyHi,style:const TextStyle(fontSize:16,height:1.45,fontFamilyFallback:kFontFallback)),
      const SizedBox(height:10),
      Text(f.whyEn,style:const TextStyle(fontSize:15,height:1.45,color:kMuted)),
      const SizedBox(height:14),
      Container(width:double.infinity,padding:const EdgeInsets.all(12),
        decoration:BoxDecoration(color:f.primary.withValues(alpha:0.10),borderRadius:BorderRadius.circular(14)),
        child:const Row(children:[Icon(Icons.settings_outlined,size:20,color:kMuted),SizedBox(width:8),
          Expanded(child:Text('You can turn this off in Settings.',style:TextStyle(fontSize:15,fontWeight:FontWeight.w700,color:kInk)))])),
      if(f.kind==FestivalKind.holi||f.kind==FestivalKind.diwali||f.kind==FestivalKind.makar)
        const Padding(padding:EdgeInsets.only(top:12),child:Text('Date Hindi panchang (tithi/surya) ke hisaab se har saal badalti hai; kuch jagah ek din ka farq ho sakta hai.',style:TextStyle(color:kMuted,fontFamilyFallback:kFontFallback))),
    ])));
}

class _IndianFlag extends StatelessWidget{
  final double height; const _IndianFlag({this.height=100});
  @override Widget build(BuildContext context)=>CustomPaint(size:Size(height*1.5,height),painter:_FlagPainter());
}
class _FlagPainter extends CustomPainter{
  @override void paint(Canvas c,Size s){
    final cols=[const Color(0xFFFF9933),Colors.white,const Color(0xFF138808)];
    for(var i=0;i<3;i++){
      final p=Path();
      for(var x=0.0;x<=s.width;x+=4){final y=s.height*i/3+math.sin(x/s.width*math.pi*2)*4; x==0?p.moveTo(x,y):p.lineTo(x,y);}
      for(var x=s.width;x>=0;x-=4){final y=s.height*(i+1)/3+math.sin(x/s.width*math.pi*2)*4;p.lineTo(x,y);}
      p.close(); c.drawPath(p,Paint()..color=cols[i]);
    }
    final centre=Offset(s.width/2,s.height/2); final r=s.height/7;
    final paint=Paint()..color=const Color(0xFF000080)..style=PaintingStyle.stroke..strokeWidth=2;
    c.drawCircle(centre,r,paint);
    for(var i=0;i<24;i++){final a=i*math.pi/12;c.drawLine(centre,centre+Offset(math.cos(a)*r,math.sin(a)*r),paint..strokeWidth=1);}
  }
  @override bool shouldRepaint(covariant CustomPainter old)=>false;
}

class _Particles extends StatefulWidget{final Festival f;const _Particles(this.f);@override State<_Particles> createState()=>_ParticlesState();}
class _ParticlesState extends State<_Particles> with SingleTickerProviderStateMixin{
  late final AnimationController _c=AnimationController(vsync:this,duration:const Duration(seconds:3));
  @override void initState(){super.initState(); if(AppSettings.animationOn.value) _c.repeat();}
  @override void dispose(){_c.dispose();super.dispose();}
  @override Widget build(BuildContext context)=>AnimatedBuilder(animation:_c,builder:(_,__)=>CustomPaint(painter:_ParticlePainter(widget.f,_c.value)));
}
class _ParticlePainter extends CustomPainter{
  final Festival f; final double t; _ParticlePainter(this.f,this.t);
  @override void paint(Canvas c,Size s){
    final rnd=math.Random(7);
    for(var i=0;i<16;i++){
      // Side walls of the popup only, never across its centre text.
      final inset=12+rnd.nextDouble()*16;
      final x=i.isEven? inset : s.width-inset;
      final y=((rnd.nextDouble()+t*(0.25+rnd.nextDouble()*0.5))%1)*s.height;
      final col=[f.primary,f.secondary,Colors.amber,Colors.green,Colors.pink][i%5].withValues(alpha:0.30);
      final p=Paint()..color=col;
      if(f.kind==FestivalKind.makar){ // kite diamond
        final path=Path()..moveTo(x,y-9)..lineTo(x+7,y)..lineTo(x,y+11)..lineTo(x-7,y)..close();c.drawPath(path,p);
      }else if(f.kind==FestivalKind.newYear){ // balloons
        _drawBalloon(c,x,y,9+i%3*2.0,col);
      }else if(f.kind==FestivalKind.diwali){ // firework sparks
        c.drawCircle(Offset(x,y),2.5,p);c.drawLine(Offset(x,y),Offset(x+8,y-8),p..strokeWidth=1.4);
      }else if(f.primary==const Color(0xFFE11D48)||f.kind==FestivalKind.hug||f.kind==FestivalKind.kiss){
        c.drawCircle(Offset(x-3,y),4,p);c.drawCircle(Offset(x+3,y),4,p);
        final path=Path()..moveTo(x-7,y+1)..lineTo(x,y+10)..lineTo(x+7,y+1)..close();c.drawPath(path,p);
      }else{
        c.save();c.translate(x,y);c.rotate(t*6+i);c.drawRect(const Rect.fromLTWH(-4,-2,8,4),p);c.restore();
      }
    }
  }
  @override bool shouldRepaint(covariant _ParticlePainter old)=>old.t!=t;
}


void _drawBalloon(Canvas c,double x,double y,double r,Color col){
  final p=Paint()..color=col;
  c.drawOval(Rect.fromCenter(center:Offset(x,y),width:r*1.7,height:r*2.1),p);
  c.drawCircle(Offset(x-r*0.35,y-r*0.45),r*0.28,Paint()..color=Colors.white.withValues(alpha:0.55));
  final knot=Path()..moveTo(x-3,y+r*1.05)..lineTo(x+3,y+r*1.05)..lineTo(x,y+r*1.35)..close();
  c.drawPath(knot,p);
  final string=Path()..moveTo(x,y+r*1.35);
  string.quadraticBezierTo(x+6,y+r*1.9,x,y+r*2.5);
  c.drawPath(string,Paint()..color=col.withValues(alpha:0.7)..style=PaintingStyle.stroke..strokeWidth=1.2);
}

/// Settings section: festival theme on/off (automatic by date) plus a
/// one-time preview picker (session only, not saved).
class FestivalSettingsCard extends StatelessWidget{
  const FestivalSettingsCard({super.key});
  @override Widget build(BuildContext context){
    return Card(child:Padding(padding:const EdgeInsets.all(6),child:Column(children:[
      ValueListenableBuilder<bool>(valueListenable:AppSettings.festivalOn,builder:(_,on,__)=>SwitchListTile(
        secondary:const Icon(Icons.celebration,color:kPrimary),
        title:const Text('Festival theme',style:TextStyle(fontWeight:FontWeight.w700,color:kInk)),
        subtitle:Text(on?'Festival wale din side-wall theme, popup aur ? details':'Band hai'),
        value:on,onChanged:AppSettings.setFestival)),
      ValueListenableBuilder<FestivalKind?>(valueListenable:festivalPreview,builder:(_,preview,__){
        final f=preview==null?null:_f[preview];
        return ListTile(
          leading:Icon(f?.icon??Icons.lock_outline,color:f?.primary??kPrimary),
          title:const Text('Preview festival theme',style:TextStyle(fontWeight:FontWeight.w700,color:kInk)),
          subtitle:Text(f==null
            ?'Developer only — PIN lagega'
            :'Preview chal raha hai: ${f.name} · ${f.hindi}'),
          trailing:f==null
            ?const Icon(Icons.chevron_right)
            :IconButton(tooltip:'Stop preview',icon:const Icon(Icons.close),
                onPressed:()=>festivalPreview.value=null),
          onTap:()=>_unlockPreview(context),
        );
      }),
    ])));
  }

  /// Permanent developer lock: preview sirf developer PIN se khulega.
  Future<void> _unlockPreview(BuildContext context) async {
    final pin = await showPinDialog(context,
        title: 'Developer PIN',
        subtitle: 'Festival preview sirf developer ke liye hai.');
    if (pin == null || !context.mounted) return;
    if (!isDeveloperPin(pin)) {
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Galat PIN — preview nahi khula')));
      return;
    }
    _pickPreview(context);
  }

  void _pickPreview(BuildContext context){
    showModalBottomSheet<void>(context:context,showDragHandle:true,
      isScrollControlled:true,builder:(ctx)=>SafeArea(child:SizedBox(
        height:MediaQuery.of(ctx).size.height*0.72,
        child:Column(children:[
          const Padding(padding:EdgeInsets.fromLTRB(22,2,22,10),
            child:Align(alignment:Alignment.centerLeft,child:Text('Preview festival theme',
              style:TextStyle(fontSize:20,fontWeight:FontWeight.w900,color:kInk)))),
          Expanded(child:ListView(children:[
            for(final f in allFestivals)
              ListTile(
                leading:CircleAvatar(backgroundColor:f.primary.withValues(alpha:0.14),
                  child:Icon(f.icon,color:f.primary,size:20)),
                title:Text(f.name,style:const TextStyle(fontWeight:FontWeight.w700,color:kInk)),
                subtitle:Text(f.hindi,style:const TextStyle(fontFamilyFallback:kFontFallback)),
                trailing:festivalPreview.value==f.kind?const Icon(Icons.check,color:kPrimary):null,
                onTap:(){
                  festivalPreview.value=f.kind;
                  Navigator.pop(ctx);
                  showFestivalPopup(context,f);
                },
              ),
          ])),
        ]))));
  }
}
