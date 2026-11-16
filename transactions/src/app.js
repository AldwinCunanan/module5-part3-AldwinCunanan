const express = require('express');
const { MongoClient, ObjectId } = require('mongodb');
const app = express();
const port = process.env.PORT || 4000;

// Enhanced logging
console.log('Starting transactions service...');
console.log('MongoDB URI:', process.env.MONGO_URI || 'mongodb://mongo:27017/bank_app');

app.use(express.json());
app.use((req, res, next) => {
  console.log(`${new Date().toISOString()} - ${req.method} ${req.url}`);
  next();
});

const mongoUri = process.env.MONGO_URI || 'mongodb://mongo:27017/bank_app';
const client = new MongoClient(mongoUri);

// Connection with retry logic
async function connectToMongo() {
  try {
    console.log('Attempting MongoDB connection...');
    await client.connect();
    await client.db().command({ ping: 1 });
    console.log('Successfully connected to MongoDB!');
  } catch (err) {
    console.error('MongoDB connection failed:', err);
    process.exit(1);
  }
}

connectToMongo();

// Route matching what the frontend and NGINX request (/api/transactions)
app.get('/api/transactions', async (req, res) => {
  console.log('Handling request for monthly transactions report');
  
  try {
    const db = client.db('bank_app');

    // Aggregate all user transactions grouped by month and year
    const pipeline = [
      { $unwind: '$transactions' },
      { 
        $addFields: {
          'transactions.date': {
            $cond: {
              if: { $eq: [{ $type: '$transactions.date' }, 'string'] },
              then: { $toDate: '$transactions.date' },
              else: '$transactions.date'
            }
          }
        }
      },
      { 
        $group: {
          _id: {
            month: { $month: '$transactions.date' },
            year: { $year: '$transactions.date' }
          },
          transactions: { 
            $push: {
              username: '$username',
              type: '$transactions.type',
              amount: '$transactions.amount',
              date: '$transactions.date'
            }
          }
        }
      },
      { $sort: { '_id.year': -1, '_id.month': -1 } }
    ];

    const transactions = await db.collection('users').aggregate(pipeline).toArray();

    console.log(`Returning ${transactions.length} monthly transaction groups`);
    res.json(transactions);
    
  } catch (err) {
    console.error('Error processing request:', err);
    res.status(500).json({ error: 'Server Error', details: err.message });
  }
});

app.listen(port, () => {
  console.log(`Transactions service running on http://localhost:${port}`);
});