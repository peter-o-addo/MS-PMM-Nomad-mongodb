db = db.getSiblingDB('admin');

try {
  var status = rs.status();
  print("Replica set already initialized");
} catch (e) {
  if (e.message.includes("no replset config")) {
    print("Initializing replica set...");
    rs.initiate({
      _id: "rs0",
      members: [{ _id: 0, host: "mongo:27017" }]
    });
    print("Replica set initialization started");
  } else {
    throw e;
  }
}

